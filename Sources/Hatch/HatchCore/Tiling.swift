import CoreGraphics

/// Window tiling targets. All math is done in a generic rect space; callers convert
/// between Cocoa (bottom-left origin) and Accessibility (top-left origin) coordinates.
public enum TilePosition: String, Codable, CaseIterable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centerThird, rightThird
    case leftTwoThirds, rightTwoThirds
    case maximize, center, almostMaximize

    public var displayName: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        case .leftThird: return "Left Third"
        case .centerThird: return "Center Third"
        case .rightThird: return "Right Third"
        case .leftTwoThirds: return "Left Two Thirds"
        case .rightTwoThirds: return "Right Two Thirds"
        case .maximize: return "Fill Screen"
        case .center: return "Center"
        case .almostMaximize: return "Almost Fill"
        }
    }

    public var symbolName: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .topLeft: return "rectangle.inset.topleft.filled"
        case .topRight: return "rectangle.inset.topright.filled"
        case .bottomLeft: return "rectangle.inset.bottomleft.filled"
        case .bottomRight: return "rectangle.inset.bottomright.filled"
        case .leftThird, .centerThird, .rightThird: return "rectangle.split.3x1"
        case .leftTwoThirds, .rightTwoThirds: return "rectangle.split.2x1"
        case .maximize: return "rectangle.fill"
        case .center: return "rectangle.center.inset.filled"
        case .almostMaximize: return "rectangle.inset.filled"
        }
    }

    /// `area` is in a top-left-origin space (y grows downward), matching Accessibility coordinates.
    /// `current` is the window's current frame, used by `.center`.
    public func rect(in area: CGRect, current: CGRect = .zero, gap: CGFloat = 0) -> CGRect {
        let a = area.insetBy(dx: gap / 2, dy: gap / 2)
        let w = a.width, h = a.height
        func r(_ x: CGFloat, _ y: CGFloat, _ cw: CGFloat, _ ch: CGFloat) -> CGRect {
            CGRect(x: a.minX + x * w, y: a.minY + y * h, width: cw * w, height: ch * h)
                .insetBy(dx: gap / 2, dy: gap / 2).integral
        }
        switch self {
        case .leftHalf: return r(0, 0, 0.5, 1)
        case .rightHalf: return r(0.5, 0, 0.5, 1)
        case .topHalf: return r(0, 0, 1, 0.5)
        case .bottomHalf: return r(0, 0.5, 1, 0.5)
        case .topLeft: return r(0, 0, 0.5, 0.5)
        case .topRight: return r(0.5, 0, 0.5, 0.5)
        case .bottomLeft: return r(0, 0.5, 0.5, 0.5)
        case .bottomRight: return r(0.5, 0.5, 0.5, 0.5)
        case .leftThird: return r(0, 0, 1.0 / 3, 1)
        case .centerThird: return r(1.0 / 3, 0, 1.0 / 3, 1)
        case .rightThird: return r(2.0 / 3, 0, 1.0 / 3, 1)
        case .leftTwoThirds: return r(0, 0, 2.0 / 3, 1)
        case .rightTwoThirds: return r(1.0 / 3, 0, 2.0 / 3, 1)
        case .maximize: return a.integral
        case .almostMaximize: return r(0.05, 0.05, 0.9, 0.9)
        case .center:
            let size = CGSize(width: min(current.width, a.width), height: min(current.height, a.height))
            return CGRect(x: a.midX - size.width / 2, y: a.midY - size.height / 2,
                          width: size.width, height: size.height).integral
        }
    }
}

public enum CoordinateSpace {
    /// Convert a rect between Cocoa screen space (origin bottom-left of the primary display)
    /// and Quartz/Accessibility space (origin top-left of the primary display). The
    /// conversion is its own inverse.
    public static func flip(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func flip(_ point: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }
}
