import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A keyboard shortcut. `keyCode` nil means "modifiers only" (e.g. hold ⌥).
struct KeyCombo: Codable, Equatable, Hashable {
    var keyCode: UInt16?
    var modifiers: UInt  // NSEvent.ModifierFlags raw value (shortcut-relevant subset)
    var keyLabel: String = ""

    var modifierFlags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers).shortcutRelevant }

    init(keyCode: UInt16?, modifiers: NSEvent.ModifierFlags, keyLabel: String = "") {
        self.keyCode = keyCode
        self.modifiers = modifiers.shortcutRelevant.rawValue
        self.keyLabel = keyLabel.isEmpty ? (keyCode.map(KeyCombo.label(for:)) ?? "") : keyLabel
    }

    static let optionTab = KeyCombo(keyCode: UInt16(kVK_Tab), modifiers: .option)

    func matches(keyCode code: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        keyCode == code && flags.shortcutRelevant == modifierFlags
    }

    var display: String { KeyCombo.symbols(for: modifierFlags) + keyLabel }

    static func symbols(for f: NSEvent.ModifierFlags) -> String {
        var s = ""
        if f.contains(.control) { s += "⌃" }
        if f.contains(.option) { s += "⌥" }
        if f.contains(.shift) { s += "⇧" }
        if f.contains(.command) { s += "⌘" }
        return s
    }

    static func label(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_Tab: return "⇥"
        case kVK_Return: return "↩"
        case kVK_Space: return "Space"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_ANSI_Grave: return "`"
        case kVK_F1: return "F1"; case kVK_F2: return "F2"; case kVK_F3: return "F3"; case kVK_F4: return "F4"
        case kVK_F5: return "F5"; case kVK_F6: return "F6"; case kVK_F7: return "F7"; case kVK_F8: return "F8"
        case kVK_F9: return "F9"; case kVK_F10: return "F10"; case kVK_F11: return "F11"; case kVK_F12: return "F12"
        default: return characterForKeyCode(keyCode)?.uppercased() ?? "#\(keyCode)"
        }
    }

    /// Uses the current keyboard layout so labels are right on non-US layouts.
    private static func characterForKeyCode(_ keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }
}

/// Click, then press a shortcut. Esc cancels, ⌫ clears (when allowed).
struct KeyRecorder: View {
    @Binding var combo: KeyCombo?
    var allowModifierOnly = false
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                Text(recording ? "Type shortcut…" : (combo?.display ?? "None"))
                    .font(.system(.body, design: .rounded).weight(.medium))
                    .frame(minWidth: 110)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .accentColor : nil)
            if combo != nil && !recording {
                Button { combo = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .onDisappear(perform: stop)
    }

    private func toggle() { recording ? stop() : start() }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .keyDown {
                if event.keyCode == UInt16(kVK_Escape) && event.modifierFlags.shortcutRelevant.isEmpty { stop(); return nil }
                // A bare letter or digit would be swallowed system-wide; only F-keys may stand alone.
                let fKeys: Set<Int> = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                                       kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
                if event.modifierFlags.shortcutRelevant.isEmpty, !fKeys.contains(Int(event.keyCode)) {
                    NSSound.beep()
                    return nil
                }
                combo = KeyCombo(keyCode: event.keyCode, modifiers: event.modifierFlags)
                stop()
                return nil
            }
            if allowModifierOnly, event.type == .flagsChanged {
                let f = event.modifierFlags.shortcutRelevant
                if !f.isEmpty { combo = KeyCombo(keyCode: nil, modifiers: f) }
            }
            return event
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Non-optional convenience wrapper.
struct RequiredKeyRecorder: View {
    @Binding var combo: KeyCombo
    var body: some View {
        KeyRecorder(combo: Binding(get: { combo }, set: { if let v = $0 { combo = v } }))
    }
}
