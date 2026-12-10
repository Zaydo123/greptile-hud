import Foundation

/// Trackpad gesture phase, mirroring `NSEvent.Phase` without depending on AppKit.
public enum GesturePhase: Sendable, Equatable {
    case mayBegin, began, changed, ended, cancelled
}

public enum GestureSwipeDirection: String, Sendable, Equatable {
    case up, down, left, right
}

/// Turns a two-finger scroll sequence (began → changed… → ended) into one swipe.
///
/// Deltas are *finger* movement: positive `dx` = fingers moved right, positive `dy` = fingers
/// moved down (callers undo "natural scrolling"). A swipe fires once, as soon as the dominant
/// axis passes `threshold` and is `dominance` times larger than the other axis, so the action
/// feels immediate instead of waiting for the fingers to lift.
///
/// It also recognises a quick two-finger touch-and-lift (scroll `mayBegin` followed by
/// `cancelled` without movement) as a tap, and two such taps in a row as a double tap.
public struct GestureSwipeRecognizer: Sendable {
    public enum Event: Equatable, Sendable {
        case swipe(GestureSwipeDirection)
        case tap
        case doubleTap
    }

    public var threshold: Double
    public var dominance: Double
    public var tapMaxDuration: TimeInterval
    public var doubleTapInterval: TimeInterval

    public private(set) var isTracking = false
    public private(set) var totalX: Double = 0
    public private(set) var totalY: Double = 0
    private var fired = false
    private var mayBeginAt: TimeInterval?
    private var lastTapAt: TimeInterval?

    public init(threshold: Double = 45, dominance: Double = 1.5,
                tapMaxDuration: TimeInterval = 0.3, doubleTapInterval: TimeInterval = 0.45) {
        self.threshold = threshold
        self.dominance = dominance
        self.tapMaxDuration = tapMaxDuration
        self.doubleTapInterval = doubleTapInterval
    }

    public mutating func feed(_ phase: GesturePhase, dx: Double = 0, dy: Double = 0, time: TimeInterval) -> Event? {
        switch phase {
        case .mayBegin:
            mayBeginAt = time
            return nil
        case .began:
            isTracking = true
            fired = false
            totalX = 0; totalY = 0
            mayBeginAt = nil
            lastTapAt = nil
            return accumulate(dx, dy)
        case .changed:
            guard isTracking else { return nil }
            return accumulate(dx, dy)
        case .ended:
            guard isTracking else { return nil }
            let e = accumulate(dx, dy)
            isTracking = false
            return e
        case .cancelled:
            if isTracking {
                isTracking = false
                return nil
            }
            guard let start = mayBeginAt else { return nil }
            mayBeginAt = nil
            guard time - start <= tapMaxDuration else { lastTapAt = nil; return nil }
            if let last = lastTapAt, time - last <= doubleTapInterval {
                lastTapAt = nil
                return .doubleTap
            }
            lastTapAt = time
            return .tap
        }
    }

    /// Forget a pending touch (e.g. the scroll began somewhere we don't handle).
    public mutating func reset() {
        isTracking = false
        fired = false
        mayBeginAt = nil
        totalX = 0; totalY = 0
    }

    private mutating func accumulate(_ dx: Double, _ dy: Double) -> Event? {
        totalX += dx; totalY += dy
        guard !fired else { return nil }
        let ax = abs(totalX), ay = abs(totalY)
        let major = max(ax, ay), minor = min(ax, ay)
        guard major >= threshold, major >= dominance * minor else { return nil }
        fired = true
        if ax >= ay { return .swipe(totalX > 0 ? .right : .left) }
        return .swipe(totalY > 0 ? .down : .up)
    }
}

/// Turns a magnify (pinch) gesture into a single pinch-in / pinch-out once the accumulated
/// magnification passes `threshold`.
public struct GesturePinchRecognizer: Sendable {
    public enum Event: Equatable, Sendable { case pinchIn, pinchOut }

    public var threshold: Double
    public private(set) var isTracking = false
    public private(set) var total: Double = 0
    private var fired = false

    public init(threshold: Double = 0.25) { self.threshold = threshold }

    public mutating func feed(_ phase: GesturePhase, magnification: Double) -> Event? {
        switch phase {
        case .mayBegin:
            return nil
        case .began:
            isTracking = true
            fired = false
            total = magnification
            return check()
        case .changed:
            guard isTracking else { return nil }
            total += magnification
            return check()
        case .ended, .cancelled:
            guard isTracking else { return nil }
            if phase == .ended { total += magnification }
            let e = phase == .ended ? check() : nil
            isTracking = false
            return e
        }
    }

    private mutating func check() -> Event? {
        guard !fired, abs(total) >= threshold else { return nil }
        fired = true
        return total < 0 ? .pinchIn : .pinchOut
    }
}
