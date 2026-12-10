import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Window actions shared by the switcher, Cmd-Tab panel, gestures and snapping shortcuts.
@MainActor
enum SwitcherActions {
    static func perform(_ action: SwitcherWindowAction, on w: WindowInfo) {
        let wm = WindowManager.shared
        switch action {
        case .close: wm.close(w)
        case .minimize: wm.setMinimized(w, !w.isMinimized)
        case .quit: wm.quit(w.app)
        case .forceQuit: wm.quit(w.app, force: true)
        case .hide: wm.hide(w.app)
        case .fullScreen:
            wm.focus(w)
            // Let the focus land before asking for full screen, or some apps ignore it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { wm.toggleFullscreen(w) }
        case .tileLeft: wm.tile(w, .leftHalf); wm.focus(w)
        case .tileRight: wm.tile(w, .rightHalf); wm.focus(w)
        case .maximize: wm.tile(w, .maximize); wm.focus(w)
        case .center: wm.tile(w, .center); wm.focus(w)
        case .nextDisplay: moveToAdjacentDisplay(w, step: 1); wm.focus(w)
        }
    }

    /// Displays ordered left-to-right (then top-to-bottom), the order used for "next display".
    static var orderedScreens: [NSScreen] {
        NSScreen.screens.sorted { a, b in
            a.frame.minX != b.frame.minX ? a.frame.minX < b.frame.minX : a.frame.maxY > b.frame.maxY
        }
    }

    static func moveToAdjacentDisplay(_ w: WindowInfo, step: Int) {
        let screens = orderedScreens
        guard screens.count > 1 else { return }
        let current = w.screen.flatMap { s in screens.firstIndex { $0.displayID == s.displayID } } ?? 0
        let target = screens[(current + step + screens.count) % screens.count]
        if w.isFullscreen { w.element.set(AXAttr.fullScreen, bool: false) }
        WindowManager.shared.move(w, to: target)
    }

    /// The frontmost app's focused window, as a `WindowInfo`.
    static func focusedWindow() -> WindowInfo? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular,
              app.processIdentifier != getpid() else { return nil }
        let appEl = AXUIElement.application(app.processIdentifier)
        appEl.setMessagingTimeout(0.25)
        guard let el = appEl.element(AXAttr.focusedWindow) ?? appEl.element(AXAttr.mainWindow),
              let id = el.windowID else { return nil }
        return WindowManager.shared.windows(for: app, includeOtherSpaces: false).first { $0.id == id }
    }
}

/// Keyboard helpers for reading typed text out of event-tap events.
enum SwitcherKeyboard {
    /// The character a key produces with only Shift applied (Option/Control/Command ignored),
    /// using the current keyboard layout. Used for search text and ⌘-letter actions while a
    /// modifier is held to keep the switcher open.
    static func character(for keyCode: UInt16, shift: Bool) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let modifierState: UInt32 = shift ? UInt32((shiftKey >> 8) & 0xFF) : 0
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), modifierState, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }

    /// Text typed by a key event. Uses the event's own string when no command-style modifiers
    /// are down (so dead keys / input methods behave), otherwise re-translates with Shift only.
    static func typedText(_ event: CGEvent, flags: NSEvent.ModifierFlags) -> String {
        if flags.isDisjoint(with: [.option, .control, .command]) {
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: chars.count, actualStringLength: &length, unicodeString: &chars)
            if length > 0 { return String(utf16CodeUnits: chars, count: length) }
        }
        return character(for: event.keyCode, shift: flags.contains(.shift)) ?? ""
    }

    static func modifiers(_ f: NSEvent.ModifierFlags) -> SwitcherKeyModifiers {
        var m: SwitcherKeyModifiers = []
        if f.contains(.command) { m.insert(.command) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.control) { m.insert(.control) }
        if f.contains(.shift) { m.insert(.shift) }
        return m
    }

    /// Modifiers physically held right now (used to catch a missed modifier-release event).
    static var currentFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(cgFlags: CGEventSource.flagsState(.combinedSessionState)).shortcutRelevant
    }
}

extension Array {
    subscript(switcherSafe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
