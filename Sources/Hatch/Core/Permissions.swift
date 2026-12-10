import AppKit
import ApplicationServices
import Combine
import CoreGraphics

/// Accessibility (window control, Dock hover, shortcuts) and Screen Recording (thumbnails)
/// are the only permissions Hatch needs for core features. Widgets that need more
/// (Calendars, Reminders) ask when they're added.
@MainActor
final class Permissions: ObservableObject {
    static let shared = Permissions()

    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var screenRecording = CGPreflightScreenCaptureAccess()
    private var timer: Timer?

    static var hasAccessibility: Bool { AXIsProcessTrusted() }
    static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    var allGranted: Bool { accessibility && screenRecording }

    private init() {}

    /// Each window that needs live permission state holds a claim; the 1 s check runs while any
    /// claim is held. Claims are identified so a late release can't drop someone else's.
    private var pollClaims: Set<UUID> = []

    @discardableResult
    func startPolling() -> UUID {
        let claim = UUID()
        pollClaims.insert(claim)
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
        return claim
    }

    func stopPolling(_ claim: UUID?) {
        guard let claim, pollClaims.remove(claim) != nil else { return }
        if pollClaims.isEmpty { timer?.invalidate(); timer = nil }
    }

    func stopAllPolling() { pollClaims.removeAll(); timer?.invalidate(); timer = nil }

    func refresh() {
        let ax = AXIsProcessTrusted()
        let sr = CGPreflightScreenCaptureAccess()
        if ax != accessibility {
            accessibility = ax
            if ax { NotificationCenter.default.post(name: .hatchAccessibilityGranted, object: nil) }
        }
        if sr != screenRecording { screenRecording = sr }
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPane("Privacy_Accessibility")
    }

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() { openPane("Privacy_ScreenCapture") }
    }

    /// Screen Recording grants only apply to a freshly started process.
    func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this process to be fully gone (teardown may restore the Dock), then reopen.
        task.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                          path, "\(getpid())"]
        try? task.run()
        NSApp.terminate(nil)
    }

    func openPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension Notification.Name {
    static let hatchAccessibilityGranted = Notification.Name("hatch.accessibilityGranted")
}
