import AppKit

/// Hides the macOS Dock while the Hatch Dock replaces it, and puts it back exactly as it was.
///
/// Hiding = `autohide` on with a 1000 s reveal delay, so the system Dock never appears. The
/// user's original values are saved first (to `dock-native-backup.json`) and restored when the
/// option is turned off, when Hatch quits, or on the next launch after a crash.
@MainActor
enum DockNativeDockHider {
    private static let domain = "com.apple.dock"
    private static let hiddenDelay = 1000.0

    static var isHiddenByHatch: Bool { DockStores.nativeDock.value.hiddenByHatch }

    /// Makes the system Dock match the desired state.
    static func sync(wantHidden: Bool) {
        if wantHidden { hide() } else { restore() }
    }

    static func hide() {
        let store = DockStores.nativeDock
        let prefs = currentPrefs()
        if !store.value.hiddenByHatch {
            // Don't mistake our own leftovers (e.g. backup file deleted) for the user's preference.
            let looksLikeOurs = (prefs.delay ?? 0) >= hiddenDelay - 1
            store.value = NativeDockBackup(hiddenByHatch: true,
                                           autohide: looksLikeOurs ? nil : prefs.autohide,
                                           autohideDelay: looksLikeOurs ? nil : prefs.delay)
            store.saveNow()
        } else if prefs.autohide == true, (prefs.delay ?? 0) >= hiddenDelay - 1 {
            return  // Already hidden.
        }
        run("/usr/bin/defaults", ["write", domain, "autohide", "-bool", "true"])
        run("/usr/bin/defaults", ["write", domain, "autohide-delay", "-float", "\(Int(hiddenDelay))"])
        restartDock()
        Log.dock.info("Hid the macOS Dock")
    }

    static func restore() {
        let store = DockStores.nativeDock
        guard store.value.hiddenByHatch else { return }
        let backup = store.value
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
        store.value = NativeDockBackup()
        store.saveNow()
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
