import AppKit

/// Hides the macOS Dock while the Hatch Dock replaces it, and puts it back exactly as it was.
///
/// Hiding = `autohide` on with a 1000 s reveal delay, so the system Dock never appears. The
/// user's original values are saved first (to `dock-native-backup.json`) and restored when the
/// option is turned off, when Hatch quits, or on the next launch after a crash.
/// The crash-recovery record for a hidden macOS Dock. Deliberately not a `PersistedStore`: it
/// describes this Mac's Dock, so settings export/import/Reset All must never touch it, and
/// probing it (at every launch, even with Hatch off) must not create any folders.
@MainActor
final class NativeDockBackupFile: ObservableObject {
    static let shared = NativeDockBackupFile()
    static var url: URL { AppPaths.supportURL.appendingPathComponent("dock-native-backup.json") }

    @Published private(set) var value: NativeDockBackup

    private init() {
        if let data = try? Data(contentsOf: Self.url),
           let v = try? JSONDecoder().decode(NativeDockBackup.self, from: data) {
            value = v
        } else {
            value = NativeDockBackup()
        }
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
    private static let hiddenDelay = 1000.0

    static var isHiddenByHatch: Bool { NativeDockBackupFile.shared.value.hiddenByHatch }

    /// Makes the system Dock match the desired state.
    static func sync(wantHidden: Bool) {
        if wantHidden { hide() } else { restore() }
    }

    static func hide() {
        let file = NativeDockBackupFile.shared
        let prefs = currentPrefs()
        if !file.value.hiddenByHatch {
            // Don't mistake our own leftovers (e.g. backup file deleted) for the user's preference.
            let looksLikeOurs = prefs.autohide == true && (prefs.delay ?? 0) >= hiddenDelay - 1
            let backup = NativeDockBackup(hiddenByHatch: true,
                                          autohide: looksLikeOurs ? nil : prefs.autohide,
                                          autohideDelay: looksLikeOurs ? nil : prefs.delay)
            // Never hide without a recovery record on disk.
            guard file.write(backup) else { return }
        } else if prefs.autohide == true, (prefs.delay ?? 0) >= hiddenDelay - 1 {
            startWatchdog(file.value)
            return  // Already hidden.
        }
        run("/usr/bin/defaults", ["write", domain, "autohide", "-bool", "true"])
        run("/usr/bin/defaults", ["write", domain, "autohide-delay", "-float", "\(Int(hiddenDelay))"])
        restartDock()
        startWatchdog(file.value)
        Log.dock.info("Hid the macOS Dock")
    }

    private static var watchdogStarted = false

    /// `applicationWillTerminate` doesn't run on a crash, force quit or SIGKILL. A tiny detached
    /// shell outlives this process and, once it is gone, restores the Dock from the backup —
    /// unless a normal quit already did (the backup no longer says hidden). Values are passed
    /// as positional arguments, never spliced into the script.
    private static func startWatchdog(_ backup: NativeDockBackup) {
        guard !watchdogStarted else { return }
        watchdogStarted = true
        let script = #"""
        while kill -0 "$1" 2>/dev/null; do sleep 2; done
        grep -q '"hiddenByHatch":true' "$2" 2>/dev/null || exit 0
        if [ -n "$3" ]; then /usr/bin/defaults write com.apple.dock autohide -bool "$3"; else /usr/bin/defaults delete com.apple.dock autohide; fi
        if [ -n "$4" ]; then /usr/bin/defaults write com.apple.dock autohide-delay -float "$4"; else /usr/bin/defaults delete com.apple.dock autohide-delay; fi
        /usr/bin/killall Dock
        printf '{"hiddenByHatch":false}' > "$2"
        """#
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "hatch-dock-watchdog",
                       "\(getpid())", NativeDockBackupFile.url.path,
                       backup.autohide.map { $0 ? "true" : "false" } ?? "",
                       backup.autohideDelay.map { "\($0)" } ?? ""]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            watchdogStarted = false
            Log.dock.error("Couldn't start the Dock watchdog: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func restore() {
        let file = NativeDockBackupFile.shared
        guard file.value.hiddenByHatch else { return }
        let backup = file.value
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
        restartDock()
        // Only forget the backup once the Dock's preferences really match it; otherwise keep it
        // so the next launch (or toggle) tries again.
        let now = currentPrefs()
        let autohideOK = now.autohide == backup.autohide || (backup.autohide == nil && now.autohide != true)
        let delayOK = backup.autohideDelay.map { abs(($0) - (now.delay ?? -1)) < 0.01 } ?? ((now.delay ?? 0) < hiddenDelay - 1)
        guard autohideOK && delayOK else {
            Log.dock.error("Restoring the macOS Dock didn't stick; will retry")
            return
        }
        file.write(NativeDockBackup())
        Log.dock.info("Restored the macOS Dock")
    }
    private static func currentPrefs() -> (autohide: Bool?, delay: Double?) {
        CFPreferencesAppSynchronize(domain as CFString)
        let autohide = CFPreferencesCopyAppValue("autohide" as CFString, domain as CFString) as? NSNumber
        let delay = CFPreferencesCopyAppValue("autohide-delay" as CFString, domain as CFString) as? NSNumber
        return (autohide?.boolValue, delay?.doubleValue)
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
