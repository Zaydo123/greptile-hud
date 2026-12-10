import AppKit

/// Detects a "shake": dragging back and forth with at least `requiredChanges` direction
/// reversals inside `window` seconds, on either axis.
struct PreviewShakeTracker {
    var requiredChanges = 4
    var window: TimeInterval = 0.7
    var minTravel: CGFloat = 12

    private var x = Axis()
    private var y = Axis()
    private var fired = false

    private struct Axis {
        var direction = 0
        var extreme: CGFloat = 0
        var origin: CGFloat = 0
        var changes: [TimeInterval] = []
        var started = false

        mutating func feed(_ value: CGFloat, time: TimeInterval, minTravel: CGFloat, window: TimeInterval) -> Int {
            if !started { started = true; origin = value; extreme = value; return 0 }
            if direction == 0 {
                let d = value - origin
                if abs(d) >= minTravel { direction = d > 0 ? 1 : -1; extreme = value }
                return 0
            }
            if (value - extreme) * CGFloat(direction) > 0 {
                extreme = value  // still moving the same way
            } else if abs(value - extreme) >= minTravel {
                direction = -direction
                extreme = value
                changes.append(time)
            }
            changes.removeAll { time - $0 > window }
            return changes.count
        }
    }

    /// Returns true exactly once per gesture when a shake is recognised.
    mutating func feed(_ translation: CGSize, time: TimeInterval) -> Bool {
        guard !fired else { return false }
        let cx = x.feed(translation.width, time: time, minTravel: minTravel, window: window)
        let cy = y.feed(translation.height, time: time, minTravel: minTravel, window: window)
        if max(cx, cy) >= requiredChanges {
            fired = true
            return true
        }
        return false
    }

    mutating func reset() { self = PreviewShakeTracker() }
}

/// Turns a two-finger trackpad scroll over a card into a single swipe direction (in terms of
/// finger movement, independent of the natural-scrolling setting).
struct PreviewSwipeTracker {
    private(set) var target: CGWindowID?
    private var accumulated = CGSize.zero
    private var fired = false
    private var active = false
    var threshold: CGFloat = 46

    enum Outcome {
        /// Not a trackpad gesture over a card; let the event through.
        case ignore
        /// Part of a gesture we own; swallow it.
        case consume
        case swipe(CGWindowID, PreviewSwipeDirection)
    }

    mutating func handle(_ event: NSEvent, cardAt: () -> CGWindowID?) -> Outcome {
        // Momentum after a gesture we handled is swallowed so nothing scrolls underneath.
        if !event.momentumPhase.isEmpty { return target != nil ? .consume : .ignore }
        let phase = event.phase
        guard !phase.isEmpty, event.hasPreciseScrollingDeltas else { return .ignore }

        if phase.contains(.began) || phase.contains(.mayBegin) || !active {
            target = cardAt()
            accumulated = .zero
            fired = false
            active = true
            if target == nil { return .ignore }
        }
        guard let target else { return .ignore }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            active = false
            return .consume
        }

        // Convert to finger movement: positive x = right, positive y = down.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        accumulated.width += event.scrollingDeltaX * sign
        accumulated.height += event.scrollingDeltaY * sign

        guard !fired else { return .consume }
        let ax = abs(accumulated.width), ay = abs(accumulated.height)
        if max(ax, ay) >= threshold {
            if ax > ay * 1.4 {
                fired = true
                return .swipe(target, accumulated.width > 0 ? .right : .left)
            } else if ay > ax * 1.4 {
                fired = true
                return .swipe(target, accumulated.height > 0 ? .down : .up)
            }
        }
        return .consume
    }

    mutating func reset() {
        target = nil
        accumulated = .zero
        fired = false
        active = false
    }
}
