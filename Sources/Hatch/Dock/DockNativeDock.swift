import AppKit

/// Hiding the macOS Dock = `autohide` on with a ~1000 s reveal delay (sentinel 1000.0421), so
/// it never appears. The
/// user's original values are saved first and restored when the option is turned off, when
/// Greptile HUD quits, by a watchdog after a crash, or on the next launch.
///
/// The crash-recovery record for a hidden macOS Dock. Deliberately not a `PersistedStore`: it
/// describes this Mac's Dock, so settings export/import/Reset All must never touch it, and
/// probing it (at every launch, even with Hatch off) must not create any folders.
@MainActor
final class NativeDockBackupFile: ObservableObject {
    static let shared = NativeDockBackupFile()
    static var url: URL { AppPaths.supportURL.appendingPathComponent("dock-native-backup.json") }

    @Published private(set) var value: NativeDockBackup

    private init() {
        value = Self.load()
    }

    /// Re-reads the file (another Greptile HUD instance may have changed it). A missing or
    /// unreadable file keeps what we already know — nothing here deletes it, so that means it
    /// was removed externally, and forgetting a "hidden" record would strand the Dock hidden.
    func reload() {
        guard let v = Self.read(), v != value else { return }
        value = v
    }

    private static func load() -> NativeDockBackup { read() ?? NativeDockBackup() }

    private static func read() -> NativeDockBackup? {
        guard let data = try? Data(contentsOf: Self.url) else { return nil }
        return try? JSONDecoder().decode(NativeDockBackup.self, from: data)
    }

    /// Writes atomically; returns false (and keeps the old value) if the write failed.
    @discardableResult
    func write(_ new: NativeDockBackup) -> Bool {
        do {
            try FileManager.default.createDirectory(at: AppPaths.supportURL, withIntermediateDirectories: true)
            try JSONEncoder().encode(new).write(to: Self.url, options: .atomic)
            value = new
            return true
        } catch {
            Log.dock.error("Couldn't save the Dock backup: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

@MainActor
enum DockNativeDockHider {
    private static let domain = "com.apple.dock"
    /// A distinctive delay, so our own leftovers can't be confused with a user who hides
    /// their Dock with a long delay themselves.
    private static let hiddenDelay = 1000.0421

    static var isHiddenByHatch: Bool { NativeDockBackupFile.shared.value.hiddenByHatch }

    /// Makes the system Dock match the desired state.
    static func sync(wantHidden: Bool) {
        if wantHidden { hide() } else { restore() }
    }

    /// Order matters: (1) save the user's values with a fresh owner token, (2) arm the crash
    /// watchdog for that token, (3) only then change the Dock. A crash at any point leaves a
    /// record and a watcher that can undo it.
    static func hide() {
        let file = NativeDockBackupFile.shared
        file.reload()
        let prefs = currentPrefs()
        var backup = file.value
        if !backup.hiddenByHatch {
            // Don't mistake our own leftovers (backup file deleted while hidden) for the user's
            // preference; restoring those would keep the Dock hidden forever.
            let looksLikeOurs = prefs.autohide == true && isOurDelay(prefs.delay)
            backup = NativeDockBackup(hiddenByHatch: true,
                                      autohide: looksLikeOurs ? nil : prefs.autohide,
                                      autohideDelay: looksLikeOurs ? nil : prefs.delay)
        }
        // A new owner retires any older watchdog, including one left by a crashed previous run.
        backup.owner = UUID().uuidString
        guard file.write(backup) else { return }  // never hide without a recovery record
        startWatchdog(owner: backup.owner!)
        if prefs.autohide == true, isOurDelay(prefs.delay) { return }  // already hidden
        run("/usr/bin/defaults", ["write", domain, "autohide", "-bool", "true"])
        run("/usr/bin/defaults", ["write", domain, "autohide-delay", "-float", "\(hiddenDelay)"])
        restartDock()
        Log.dock.info("Hid the macOS Dock")
    }

    private static func isOurDelay(_ d: Double?) -> Bool { d.map { abs($0 - hiddenDelay) < 0.001 } ?? false }

    static func restore() {
        let file = NativeDockBackupFile.shared
        file.reload()
        guard file.value.hiddenByHatch else { return }
        let backup = file.value
        apply(backup)
        restartDock()
        // Only forget the backup (and stand the watchdog down) once the Dock's preferences
        // really match it; otherwise keep both so a later toggle, quit or launch retries.
        guard matches(backup, currentPrefs()) else {
            Log.dock.error("Restoring the macOS Dock didn't stick; will retry")
            return
        }
        guard file.write(NativeDockBackup()) else { return }
        stopWatchdog()
        Log.dock.info("Restored the macOS Dock")
    }

    private static func apply(_ backup: NativeDockBackup) {
        if let autohide = backup.autohide {
            run("/usr/bin/defaults", ["write", domain, "autohide", "-bool", autohide ? "true" : "false"])
        } else {
            run("/usr/bin/defaults", ["delete", domain, "autohide"])
        }
        if let delay = backup.autohideDelay {
            run("/usr/bin/defaults", ["write", domain, "autohide-delay", "-float", "\(delay)"])
        } else {
            run("/usr/bin/defaults", ["delete", domain, "autohide-delay"])
        }
    }

    /// Pairwise and presence-exact: a key the user never set must be absent again.
    static func matches(_ backup: NativeDockBackup, _ now: (autohide: Bool?, delay: Double?)) -> Bool {
        let autohideOK = backup.autohide == now.autohide
        let delayOK: Bool
        switch (backup.autohideDelay, now.delay) {
        case (nil, nil): delayOK = true
        case let (want?, got?): delayOK = abs(want - got) < 0.01
        default: delayOK = false
        }
        return autohideOK && delayOK
    }

    // MARK: Crash watchdog

    private static var watchdog: Process?

    /// `applicationWillTerminate` doesn't run on a crash, force quit or SIGKILL. A tiny detached
    /// shell outlives this process and, once it's gone, restores the Dock from the backup file —
    /// but only while the file is still owned by *this* hide (a restore clears the owner; a later
    /// hide or the next launch replaces it). It clears the record only after the Dock's
    /// preferences verifiably match it. Values come from the file via plutil and arguments are
    /// positional, so nothing is spliced into the script.
    private static func startWatchdog(owner: String) {
        stopWatchdog()
        let script = #"""
        pid=$1; f=$2; owner=$3
        while kill -0 "$pid" 2>/dev/null; do sleep 1; done
        ours() { [ "$(/usr/bin/plutil -extract owner raw -o - "$f" 2>/dev/null)" = "$owner" ]; }
        ours || exit 0
        [ "$(/usr/bin/plutil -extract hiddenByHatch raw -o - "$f" 2>/dev/null)" = "true" ] || exit 0
        if ah=$(/usr/bin/plutil -extract autohide raw -o - "$f" 2>/dev/null); then
          /usr/bin/defaults write com.apple.dock autohide -bool "$ah"
        else
          /usr/bin/defaults delete com.apple.dock autohide 2>/dev/null
        fi
        if dl=$(/usr/bin/plutil -extract autohideDelay raw -o - "$f" 2>/dev/null); then
          /usr/bin/defaults write com.apple.dock autohide-delay -float "$dl"
        else
          /usr/bin/defaults delete com.apple.dock autohide-delay 2>/dev/null
        fi
        /usr/bin/killall Dock
        if [ -n "$ah" ]; then
          want=0; [ "$ah" = "true" ] && want=1
          [ "$(/usr/bin/defaults read com.apple.dock autohide 2>/dev/null)" = "$want" ] || exit 1
        else
          /usr/bin/defaults read com.apple.dock autohide >/dev/null 2>&1 && exit 1
        fi
        if [ -n "$dl" ]; then
          got=$(/usr/bin/defaults read com.apple.dock autohide-delay 2>/dev/null) || exit 1
          /usr/bin/awk -v a="$got" -v b="$dl" 'BEGIN { d = a - b; if (d < 0) d = -d; exit !(d < 0.01) }' || exit 1
        else
          /usr/bin/defaults read com.apple.dock autohide-delay >/dev/null 2>&1 && exit 1
        fi
        ours || exit 0
        printf '{"hiddenByHatch":false}' > "$f.$$" && /bin/mv -f "$f.$$" "$f"
        """#
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "hatch-dock-watchdog", "\(getpid())", NativeDockBackupFile.url.path, owner]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            watchdog = p
        } catch {
            Log.dock.error("Couldn't start the Dock watchdog: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func stopWatchdog() {
        if let w = watchdog, w.isRunning { w.terminate() }
        watchdog = nil
    }

    // MARK: Helpers

    /// The user's own persistent Dock values (not merged with global or managed domains).
    private static func currentPrefs() -> (autohide: Bool?, delay: Double?) {
        CFPreferencesAppSynchronize(domain as CFString)
        func value(_ key: String) -> NSNumber? {
            CFPreferencesCopyValue(key as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSNumber
        }
        return (value("autohide")?.boolValue, value("autohide-delay")?.doubleValue)
    }

    private static func restartDock() {
        run("/usr/bin/killall", ["Dock"])
    }

    /// Runs a tool and waits for it (these finish in milliseconds; waiting keeps the
    /// write → restart order and lets `applicationWillTerminate` finish the restore).
    private static func run(_ tool: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            Log.dock.error("Failed to run \(tool): \(error.localizedDescription)")
        }
    }
}
