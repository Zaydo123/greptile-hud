import AppKit
import Combine

/// Hatch inside Greptile HUD: Dock window previews, an Alt-Tab window switcher, Cmd-Tab
/// enhancement, window gestures and snapping, Folder Pop, media controls, an optional Dock
/// replacement and its widgets. Everything here is local: no data leaves the Mac.
///
/// Off by default. While off nothing below runs: no event tap, no Accessibility observers, no
/// Screen Recording or Calendar prompts. The one exception is crash recovery: if a previous run
/// hid the macOS Dock and never restored it, launch restores it.
@MainActor
final class HatchFeature {
    static let shared = HatchFeature()
    private static let enabledKey = "hatch.enabled"

    private(set) var isEnabled = UserDefaults.standard.bool(forKey: HatchFeature.enabledKey)
    private var running = false
    private var cancellables: Set<AnyCancellable> = []
    private var axToken: NSObjectProtocol?

    private init() {}

    /// Called once at launch.
    func start() {
        if isEnabled {
            startModules()
        } else if DockNativeDockHider.isHiddenByHatch {
            DockNativeDockHider.restore()
        }
    }

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            startModules()
            if !Permissions.hasAccessibility || !Permissions.hasScreenRecording || !CoreSettings.general.value.checkedOnboarding {
                OnboardingWindowController.shared.show()
            }
        } else {
            stopModules()
        }
    }

    /// Called from `applicationWillTerminate`; always gives the macOS Dock back.
    func terminate() {
        if running { stopModules() }
    }

    func openSettings(pane: String? = nil) { SettingsWindowController.shared.show(pane: pane) }
    func openPermissions() { OnboardingWindowController.shared.show() }
    func showSwitcher() { Services.switcher?.showSwitcher(scope: .all) }

    var needsPermissions: Bool { !Permissions.hasAccessibility || !Permissions.hasScreenRecording }

    // MARK: Lifecycle

    private func startModules() {
        guard !running else { return }
        running = true
        CoreSettings.registerPanes()
        WindowFilters.registerPane()
        WindowManager.shared.includeOtherSpaces = CoreSettings.general.value.includeOtherSpaces
        CoreSettings.general.$value
            .map(\.includeOtherSpaces).removeDuplicates()
            .sink { WindowManager.shared.includeOtherSpaces = $0 }
            .store(in: &cancellables)
        axToken = NotificationCenter.default.addObserver(forName: .hatchAccessibilityGranted, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { InputTap.shared.restart() }
        }

        WindowManager.shared.start()
        NativeDockObserver.shared.start()
        PreviewsModule.start()
        SwitcherModule.start()
        WidgetsModule.start()
        DockModule.start()
    }

    private func stopModules() {
        guard running else { return }
        running = false
        DockModule.stop()      // restores the macOS Dock if Hatch hid it
        SwitcherModule.stop()
        PreviewsModule.stop()
        WidgetsModule.stop()
        NativeDockObserver.shared.stop()
        WindowManager.shared.stop()
        InputTap.shared.stop()
        Permissions.shared.stopPolling()
        cancellables.removeAll()
        if let axToken { NotificationCenter.default.removeObserver(axToken) }
        axToken = nil
    }
}
