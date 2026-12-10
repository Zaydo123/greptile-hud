import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController {
    static let shared = OnboardingWindowController()
    private var window: NSWindow?
    private var closeToken: NSObjectProtocol?
    private var pollClaim: UUID?

    func show() {
        if window == nil {
            pollClaim = Permissions.shared.startPolling()
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.title = "Welcome to Hatch"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: OnboardingView { [weak self] in self?.close() })
            w.center()
            window = w
            // Closing releases the window, so the next show() builds a fresh one and re-claims polling.
            closeToken = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.release() }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        CoreSettings.general.value.checkedOnboarding = true
        window?.close()
    }

    /// Closes and releases the window without marking onboarding done (Hatch switched off).
    func teardown() {
        let w = window
        release()
        w?.close()
    }

    private func release() {
        guard let w = window else { return }
        if let closeToken { NotificationCenter.default.removeObserver(closeToken) }
        closeToken = nil
        window = nil
        Permissions.shared.stopPolling(pollClaim)
        pollClaim = nil
        DispatchQueue.main.async { w.contentView = nil }
    }
}

struct OnboardingView: View {
    @ObservedObject private var permissions = Permissions.shared
    let done: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "door.left.hand.open")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.tint)
                .padding(.top, 24)
            Text("Welcome to Hatch").font(.largeTitle.weight(.semibold))
            Text("Window previews, a window switcher and a fully customizable Dock — free, open source and 100% local.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 12) {
                step(title: "Accessibility", detail: "See which Dock icon you hover, read window titles, and focus, move, minimize or close windows.",
                     granted: permissions.accessibility, action: permissions.requestAccessibility)
                step(title: "Screen Recording", detail: "Draw live window thumbnails. Images are kept in memory only — never saved or sent anywhere.",
                     granted: permissions.screenRecording, action: permissions.requestScreenRecording)
            }
            .padding(.horizontal, 28)
            HStack(spacing: 8) {
                Text("Granted but still shown as missing? macOS applies Screen Recording after a restart.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Relaunch Greptile HUD") { permissions.relaunch() }.controlSize(.small)
            }
            HStack {
                Button("Open Settings") { SettingsWindowController.shared.show(); done() }
                Spacer()
                Button(permissions.allGranted ? "Get Started" : "Continue Without All Permissions", action: done)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 28).padding(.bottom, 24)
        }
        .frame(width: 560)
    }

    private func step(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2).foregroundStyle(granted ? .green : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !granted { Button("Grant", action: action) }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05)))
    }
}
