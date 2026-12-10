import AppKit
import ApplicationServices

/// Notices Mission Control / App Exposé / Show Desktop through the Dock's Accessibility
/// notifications, so previews can get out of the way.
@MainActor
final class PreviewMissionControlWatcher {
    private var observer: AXNotificationObserver?
    private var pid: pid_t = 0
    var onActivate: (() -> Void)?

    private static let notifications = ["AXExposeShowAllWindows", "AXExposeShowFrontWindows", "AXExposeShowDesktop"]

    /// Attaches (or re-attaches after a Dock restart). Cheap when already attached.
    func refresh() {
        guard Permissions.hasAccessibility,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return }
        guard dock.processIdentifier != pid || observer == nil else { return }
        observer?.invalidate()
        pid = dock.processIdentifier
        observer = AXNotificationObserver(pid: pid) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.onActivate?() }
        }
        let element = AXUIElement.application(pid)
        for n in Self.notifications { observer?.add(n, to: element) }
    }

    func stop() {
        observer?.invalidate()
        observer = nil
        pid = 0
    }
}
