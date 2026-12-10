import AppKit

enum ScreenEdge: String, Codable, CaseIterable, Identifiable {
    case bottom, left, right, top
    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }
    var isVertical: Bool { self == .left || self == .right }
}

extension NSScreen {
    static var primary: NSScreen? { NSScreen.screens.first }
    static var primaryHeight: CGFloat { primary?.frame.height ?? 0 }

    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// Stable identifier that survives reboots and reconnection (display UUID).
    var stableID: String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return "\(displayID)"
    }

    /// Visible frame in Accessibility (top-left origin) coordinates.
    var axVisibleFrame: CGRect { CoordinateSpace.flip(visibleFrame, primaryScreenHeight: NSScreen.primaryHeight) }
    var axFrame: CGRect { CoordinateSpace.flip(frame, primaryScreenHeight: NSScreen.primaryHeight) }

    /// Inclusive of the top and right edges (NSMouseInRect excludes them, which loses the
    /// pointer when it sits on the menu bar's top pixel row).
    static func containing(cocoaPoint p: CGPoint) -> NSScreen? {
        screens.first { NSMouseInRect(p, $0.frame, false) }
            ?? screens.first { p.x >= $0.frame.minX && p.x <= $0.frame.maxX && p.y >= $0.frame.minY && p.y <= $0.frame.maxY }
    }

    func isSameDisplay(as other: NSScreen?) -> Bool { other.map { $0.displayID == displayID } ?? false }

    static func containing(axRect r: CGRect) -> NSScreen? {
        let cocoa = CoordinateSpace.flip(r, primaryScreenHeight: primaryHeight)
        return screens.max { a, b in
            a.frame.intersection(cocoa).area < b.frame.intersection(cocoa).area
        }
    }

    static var underMouse: NSScreen? { containing(cocoaPoint: NSEvent.mouseLocation) ?? main }
}

extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

enum Geometry {
    static func axToCocoa(_ r: CGRect) -> CGRect { CoordinateSpace.flip(r, primaryScreenHeight: NSScreen.primaryHeight) }
    static func cocoaToAX(_ r: CGRect) -> CGRect { CoordinateSpace.flip(r, primaryScreenHeight: NSScreen.primaryHeight) }
    static func axToCocoa(_ p: CGPoint) -> CGPoint { CoordinateSpace.flip(p, primaryScreenHeight: NSScreen.primaryHeight) }
    static func cocoaToAX(_ p: CGPoint) -> CGPoint { CoordinateSpace.flip(p, primaryScreenHeight: NSScreen.primaryHeight) }

    /// Current mouse location in Accessibility coordinates.
    static var mouseAX: CGPoint { cocoaToAX(NSEvent.mouseLocation) }
}
