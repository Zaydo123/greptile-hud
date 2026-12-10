import AppKit
import ApplicationServices

// Private but long-stable SPI used by every window manager on macOS (AltTab, Rectangle, yabai…)
// to map an Accessibility window element to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
@discardableResult
func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

// Creates an AX element from a remote token. Used to discover windows that live on other
// Spaces, which `kAXWindowsAttribute` does not return.
@_silgen_name("_AXUIElementCreateWithRemoteToken")
func _AXUIElementCreateWithRemoteToken(_ data: CFData) -> Unmanaged<AXUIElement>?

enum AXAttr {
    static let windows = kAXWindowsAttribute as String
    static let title = kAXTitleAttribute as String
    static let role = kAXRoleAttribute as String
    static let subrole = kAXSubroleAttribute as String
    static let position = kAXPositionAttribute as String
    static let size = kAXSizeAttribute as String
    static let minimized = kAXMinimizedAttribute as String
    static let main = kAXMainAttribute as String
    static let focused = kAXFocusedAttribute as String
    static let focusedWindow = kAXFocusedWindowAttribute as String
    static let mainWindow = kAXMainWindowAttribute as String
    static let children = kAXChildrenAttribute as String
    static let selectedChildren = kAXSelectedChildrenAttribute as String
    static let closeButton = kAXCloseButtonAttribute as String
    static let minimizeButton = kAXMinimizeButtonAttribute as String
    static let fullScreenButton = kAXFullScreenButtonAttribute as String
    static let fullScreen = "AXFullScreen"
    static let url = kAXURLAttribute as String
    static let hidden = kAXHiddenAttribute as String
    static let frontmost = kAXFrontmostAttribute as String
    static let menuBar = kAXMenuBarAttribute as String
    static let enabled = kAXEnabledAttribute as String
    static let isApplicationRunning = "AXIsApplicationRunning"
    static let menuItemCmdChar = kAXMenuItemCmdCharAttribute as String
    static let menuItemCmdModifiers = kAXMenuItemCmdModifiersAttribute as String
}

extension AXUIElement {
    static var systemWide: AXUIElement { AXUIElementCreateSystemWide() }

    static func application(_ pid: pid_t) -> AXUIElement { AXUIElementCreateApplication(pid) }

    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    func string(_ attribute: String) -> String? { value(attribute) as? String }
    func bool(_ attribute: String) -> Bool? { (value(attribute) as? NSNumber)?.boolValue }

    func element(_ attribute: String) -> AXUIElement? {
        guard let v = value(attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    func elements(_ attribute: String) -> [AXUIElement] {
        guard let arr = value(attribute) as? [AnyObject] else { return [] }
        return arr.compactMap { obj in
            CFGetTypeID(obj) == AXUIElementGetTypeID() ? (obj as! AXUIElement) : nil
        }
    }

    var children: [AXUIElement] { elements(AXAttr.children) }
    var role: String? { string(AXAttr.role) }
    var subrole: String? { string(AXAttr.subrole) }
    var title: String? { string(AXAttr.title) }

    var position: CGPoint? {
        guard let v = value(AXAttr.position), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    var size: CGSize? {
        guard let v = value(AXAttr.size), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    /// Frame in Accessibility coordinates (top-left origin of the primary display).
    var frame: CGRect? {
        guard let p = position, let s = size else { return nil }
        return CGRect(origin: p, size: s)
    }

    var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(self, &pid) == .success ? pid : nil
    }

    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(self, &id) == .success && id != 0 ? id : nil
    }

    var url: URL? {
        if let u = value(AXAttr.url) as? URL { return u }
        if let s = value(AXAttr.url) as? String { return URL(string: s) }
        return nil
    }

    @discardableResult
    func set(_ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, attribute as CFString, value) == .success
    }

    @discardableResult
    func set(_ attribute: String, bool: Bool) -> Bool {
        set(attribute, (bool ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef)
    }

    @discardableResult
    func setPosition(_ point: CGPoint) -> Bool {
        var p = point
        guard let v = AXValueCreate(.cgPoint, &p) else { return false }
        return set(AXAttr.position, v)
    }

    @discardableResult
    func setSize(_ size: CGSize) -> Bool {
        var s = size
        guard let v = AXValueCreate(.cgSize, &s) else { return false }
        return set(AXAttr.size, v)
    }

    @discardableResult
    func perform(_ action: String) -> Bool {
        AXUIElementPerformAction(self, action as CFString) == .success
    }

    func setMessagingTimeout(_ seconds: Float) {
        AXUIElementSetMessagingTimeout(self, seconds)
    }

    /// Element under a point in Accessibility (top-left origin) coordinates.
    static func element(at point: CGPoint) -> AXUIElement? {
        var el: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &el) == .success
        else { return nil }
        return el
    }
}

/// Thin Swift wrapper over AXObserver that delivers notifications on the main run loop.
final class AXNotificationObserver {
    typealias Handler = (_ element: AXUIElement, _ notification: String) -> Void

    private var observer: AXObserver?
    private let handler: Handler
    let pid: pid_t
    private var registered: [(AXUIElement, String)] = []

    init?(pid: pid_t, handler: @escaping Handler) {
        self.pid = pid
        self.handler = handler
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let me = Unmanaged<AXNotificationObserver>.fromOpaque(refcon).takeUnretainedValue()
            me.handler(element, notification as String)
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return nil }
        observer = obs
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
    }

    @discardableResult
    func add(_ notification: String, to element: AXUIElement) -> Bool {
        guard let observer else { return false }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let err = AXObserverAddNotification(observer, element, notification as CFString, refcon)
        if err == .success || err == .notificationAlreadyRegistered {
            registered.append((element, notification))
            return true
        }
        return false
    }

    func invalidate() {
        guard let observer else { return }
        for (el, n) in registered { AXObserverRemoveNotification(observer, el, n as CFString) }
        registered.removeAll()
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        self.observer = nil
    }

    deinit { invalidate() }
}
