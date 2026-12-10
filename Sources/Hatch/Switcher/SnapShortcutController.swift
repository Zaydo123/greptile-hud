import AppKit

/// Global shortcuts that tile the focused window or move it between displays.
@MainActor
final class SnapShortcutController {
    private enum Command {
        case tile(TilePosition)
        case display(step: Int)
    }

    private var tapID: UUID?
    private var swallowedKeyUps: Set<UInt16> = []

    func start() {
        guard tapID == nil else { return }
        tapID = InputTap.shared.addHandler(priority: 60) { [weak self] type, event in
            self?.handle(type, event) ?? false
        }
    }

    func stop() {
        if let tapID { InputTap.shared.removeHandler(tapID) }
        tapID = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .keyDown:
            guard let command = match(event) else { return false }
            swallowedKeyUps.insert(event.keyCode)
            if !event.isAutorepeat {
                DispatchQueue.main.async { Self.run(command) }
            }
            return true
        case .keyUp:
            return swallowedKeyUps.remove(event.keyCode) != nil
        default:
            return false
        }
    }

    private func match(_ event: CGEvent) -> Command? {
        let s = SwitcherStores.gestures.value
        guard !s.snapShortcuts.isEmpty || s.nextDisplayShortcut != nil || s.previousDisplayShortcut != nil else { return nil }
        let code = event.keyCode
        let flags = event.modifierFlags.shortcutRelevant
        for (raw, combo) in s.snapShortcuts where combo.matches(keyCode: code, flags: flags) {
            if let position = TilePosition(rawValue: raw) { return .tile(position) }
        }
        if s.nextDisplayShortcut?.matches(keyCode: code, flags: flags) == true { return .display(step: 1) }
        if s.previousDisplayShortcut?.matches(keyCode: code, flags: flags) == true { return .display(step: -1) }
        return nil
    }

    private static func run(_ command: Command) {
        guard let w = SwitcherActions.focusedWindow() else { NSSound.beep(); return }
        switch command {
        case .tile(let position): WindowManager.shared.tile(w, position)
        case .display(let step): SwitcherActions.moveToAdjacentDisplay(w, step: step)
        }
    }
}
