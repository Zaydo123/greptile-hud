import AppKit
import CoreGraphics

/// One shared CGEventTap for the whole app. Feature modules register handlers instead of
/// creating their own taps (several taps add latency and are a common source of input lag).
///
/// Handlers run on the main thread in priority order (highest first). Return `true` to
/// swallow the event so the system and other handlers never see it. Mouse-move events are
/// delivered too: handlers must return quickly and bail out early on types they ignore.
@MainActor
final class InputTap {
    static let shared = InputTap()

    typealias Handler = (_ type: CGEventType, _ event: CGEvent) -> Bool

    private struct Entry { let id: UUID; let priority: Int; let handler: Handler }
    private var entries: [Entry] = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    /// NSEvent gesture types are delivered through CGEventTaps with these raw values.
    static let gestureType = CGEventType(rawValue: 29)!
    static let magnifyType = CGEventType(rawValue: 30)!

    var isRunning: Bool { tap != nil }

    private init() {}

    @discardableResult
    func addHandler(priority: Int = 0, _ handler: @escaping Handler) -> UUID {
        let id = UUID()
        entries.append(Entry(id: id, priority: priority, handler: handler))
        entries.sort { $0.priority > $1.priority }
        if tap == nil { start() }
        return id
    }

    func removeHandler(_ id: UUID) { entries.removeAll { $0.id == id } }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged,
                                    .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp, .scrollWheel,
                                    .mouseMoved, .leftMouseDragged, .rightMouseDragged,
                                    Self.gestureType, Self.magnifyType]
        var mask: CGEventMask = 0
        for t in types { mask |= (1 << CGEventMask(t.rawValue)) }

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<InputTap>.fromOpaque(refcon).takeUnretainedValue()
            let swallow = MainActor.assumeIsolated { me.dispatch(type, event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            Log.input.error("Event tap creation failed (Accessibility permission missing?)")
            return false
        }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    /// Removes the event tap (handlers stay registered; `start()` re-arms it).
    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
    }

    /// Recreate the tap, e.g. after the user grants Accessibility permission.
    func restart() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
        start()
    }

    private func dispatch(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        for e in entries where e.handler(type, event) { return true }
        return false
    }
}

extension CGEvent {
    var keyCode: UInt16 { UInt16(getIntegerValueField(.keyboardEventKeycode)) }
    var isAutorepeat: Bool { getIntegerValueField(.keyboardEventAutorepeat) != 0 }
    /// Location in Accessibility (top-left origin) coordinates.
    var axLocation: CGPoint { location }
    var modifierFlags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(cgFlags: flags) }
}

extension NSEvent.ModifierFlags {
    init(cgFlags: CGEventFlags) {
        var f: NSEvent.ModifierFlags = []
        if cgFlags.contains(.maskCommand) { f.insert(.command) }
        if cgFlags.contains(.maskAlternate) { f.insert(.option) }
        if cgFlags.contains(.maskControl) { f.insert(.control) }
        if cgFlags.contains(.maskShift) { f.insert(.shift) }
        if cgFlags.contains(.maskSecondaryFn) { f.insert(.function) }
        self = f
    }

    /// Only the four modifiers that matter for shortcuts.
    var shortcutRelevant: NSEvent.ModifierFlags { intersection([.command, .option, .control, .shift]) }
}
