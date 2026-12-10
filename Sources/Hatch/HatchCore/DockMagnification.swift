import Foundation

/// Pure math behind the Hatch Dock: magnification falloff, spring animation and the
/// main-axis layout of dock slots. Everything works in a 1-D "main axis" space (x for a
/// horizontal dock, y for a vertical one) so it is independent of the dock's edge.
public enum DockMagnificationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    public var id: String { rawValue }
    /// No magnification.
    case off
    /// Classic magnification focused on the hovered icon and its direct neighbours.
    case normal
    /// Broad cosine wave rippling across several neighbours.
    case wavy
    /// Only the hovered icon pops up, with a springy overshoot; neighbours don't move.
    case bounce

    /// Whether magnified icons push their neighbours apart (bounce pops in place instead).
    public var affectsLayout: Bool { self == .normal || self == .wavy }
}

public enum DockMagnifier {
    /// Falloff in 0...1 for a normalised distance `x` (0 = under the pointer, ≥1 = out of reach).
    public static func falloff(_ mode: DockMagnificationMode, _ x: Double) -> Double {
        let x = abs(x)
        guard x < 1 else { return 0 }
        switch mode {
        case .off:
            return 0
        case .normal:
            // Gaussian, rescaled so it reaches exactly 0 at the edge of the reach.
            let sigma = 0.36
            let edge = exp(-1 / (2 * sigma * sigma))
            let g = exp(-(x * x) / (2 * sigma * sigma))
            return max(0, (g - edge) / (1 - edge))
        case .wavy:
            return (1 + cos(Double.pi * x)) / 2
        case .bounce:
            return 0
        }
    }

    /// Target scale (≥1) for every slot.
    /// - Parameters:
    ///   - centers: base (unmagnified) slot centres on the main axis.
    ///   - magnifies: whether each slot magnifies (separators, spacers and widgets don't).
    ///   - pointer: pointer position on the main axis, nil when the pointer is not over the dock.
    ///   - hovered: index of the hovered slot (used by `.bounce`).
    ///   - iconSize: base icon size; `reach` is measured in icon sizes on each side.
    ///   - maxScale: scale of an icon directly under the pointer.
    public static func targetScales(centers: [Double], magnifies: [Bool], pointer: Double?, hovered: Int?,
                                    iconSize: Double, maxScale: Double, reach: Double,
                                    mode: DockMagnificationMode) -> [Double] {
        var out = Array(repeating: 1.0, count: centers.count)
        guard let pointer, maxScale > 1, iconSize > 0 else { return out }
        switch mode {
        case .off:
            return out
        case .bounce:
            if let h = hovered, out.indices.contains(h), magnifies.indices.contains(h), magnifies[h] { out[h] = maxScale }
            return out
        case .normal, .wavy:
            let span = max(0.5, reach) * iconSize
            for i in centers.indices where i < magnifies.count && magnifies[i] {
                let x = abs(pointer - centers[i]) / span
                out[i] = 1 + (maxScale - 1) * falloff(mode, x)
            }
            return out
        }
    }
}

/// A damped harmonic spring integrated with fixed sub-steps (stable at any frame rate).
public struct DockSpring: Equatable, Sendable {
    public var value: Double
    public var velocity: Double = 0
    public var target: Double
    public var stiffness: Double
    /// Damping ratio: 1 = critically damped, < 1 overshoots.
    public var dampingRatio: Double

    public init(value: Double, target: Double? = nil, stiffness: Double = 320, dampingRatio: Double = 1) {
        self.value = value
        self.target = target ?? value
        self.stiffness = stiffness
        self.dampingRatio = dampingRatio
    }

    public var isSettled: Bool { abs(value - target) < 0.0005 && abs(velocity) < 0.005 }

    public mutating func step(_ dt: Double) {
        guard dt > 0 else { return }
        if isSettled { value = target; velocity = 0; return }
        let damping = 2 * dampingRatio * stiffness.squareRoot()
        var remaining = min(dt, 0.1)
        let h = 1.0 / 480
        while remaining > 0 {
            let s = min(h, remaining)
            let accel = -stiffness * (value - target) - damping * velocity
            velocity += accel * s
            value += velocity * s
            remaining -= s
        }
        if isSettled { value = target; velocity = 0 }
    }

    public mutating func snap(to v: Double) { value = v; target = v; velocity = 0 }
}

/// One slot on the dock's main axis.
public struct DockSlot: Equatable, Sendable {
    public var length: Double
    public var isFlexible: Bool
    public var magnifies: Bool
    public init(length: Double, isFlexible: Bool = false, magnifies: Bool = true) {
        self.length = length; self.isFlexible = isFlexible; self.magnifies = magnifies
    }
}

public struct DockLayoutResult: Equatable, Sendable {
    /// Leading edge of every slot.
    public var starts: [Double]
    public var lengths: [Double]
    /// Extent of the content (excluding padding).
    public var contentStart: Double
    public var contentEnd: Double

    public func center(_ i: Int) -> Double { starts[i] + lengths[i] / 2 }
    public var centers: [Double] { starts.indices.map(center) }
}

public enum DockLayoutEngine {
    /// Total base length of the slots including spacing (no padding), flexible slots at their minimum.
    public static func naturalLength(_ slots: [DockSlot], spacing: Double) -> Double {
        guard !slots.isEmpty else { return 0 }
        return slots.reduce(0) { $0 + $1.length } + spacing * Double(slots.count - 1)
    }

    /// Lays slots out without magnification.
    /// - Parameters:
    ///   - origin: main-axis coordinate where the content starts when `fill` is nil.
    ///   - fill: when set, the content is stretched across `fill` by growing flexible slots;
    ///     if there are no flexible slots it's centred inside `fill`.
    public static func baseLayout(_ slots: [DockSlot], spacing: Double, origin: Double,
                                  fill: ClosedRange<Double>? = nil) -> DockLayoutResult {
        var lengths = slots.map(\.length)
        var start = origin
        let natural = naturalLength(slots, spacing: spacing)
        if let fill {
            let available = fill.upperBound - fill.lowerBound
            let flexCount = slots.filter(\.isFlexible).count
            let extra = max(0, available - natural)
            if flexCount > 0 {
                let each = extra / Double(flexCount)
                for i in slots.indices where slots[i].isFlexible { lengths[i] += each }
                start = fill.lowerBound
            } else {
                start = fill.lowerBound + extra / 2
            }
        }
        var starts: [Double] = []
        var cursor = start
        for l in lengths {
            starts.append(cursor)
            cursor += l + spacing
        }
        let end = slots.isEmpty ? start : cursor - spacing
        return DockLayoutResult(starts: starts, lengths: lengths, contentStart: start, contentEnd: end)
    }

    /// Applies magnification `scales` to a base layout, growing the content around the pointer
    /// so the point under the pointer stays put (no jitter while moving along the dock).
    public static func magnify(_ base: DockLayoutResult, scales: [Double], pointer: Double?, spacing: Double) -> DockLayoutResult {
        let n = base.starts.count
        guard n > 0, scales.count == n else { return base }
        let grown = (0..<n).map { base.lengths[$0] * max(scales[$0], 0) }
        let growth = (0..<n).map { grown[$0] - base.lengths[$0] }
        let totalGrowth = growth.reduce(0, +)
        guard totalGrowth > 0.0001 else { return base }

        // Growth that spreads towards the leading side.
        var leading = 0.0
        if let p = pointer {
            for i in 0..<n {
                let cellStart = base.starts[i] - spacing / 2
                let cellEnd = base.starts[i] + base.lengths[i] + spacing / 2
                if p >= cellEnd {
                    leading += growth[i]
                } else if p > cellStart {
                    let t = (p - cellStart) / max(cellEnd - cellStart, 0.0001)
                    leading += growth[i] * t
                }
            }
        } else {
            leading = totalGrowth / 2
        }
        var starts: [Double] = []
        var cursor = base.contentStart - leading
        for l in grown {
            starts.append(cursor)
            cursor += l + spacing
        }
        return DockLayoutResult(starts: starts, lengths: grown, contentStart: base.contentStart - leading,
                                contentEnd: cursor - spacing)
    }

    /// Shifts a layout so it stays inside `bounds` (e.g. a magnified dock near the screen ends).
    /// If it's longer than `bounds` it's centred on it.
    public static func clamp(_ layout: DockLayoutResult, to bounds: ClosedRange<Double>) -> DockLayoutResult {
        let length = layout.contentEnd - layout.contentStart
        var shift = 0.0
        if length > bounds.upperBound - bounds.lowerBound {
            shift = (bounds.lowerBound + bounds.upperBound) / 2 - (layout.contentStart + layout.contentEnd) / 2
        } else if layout.contentStart < bounds.lowerBound {
            shift = bounds.lowerBound - layout.contentStart
        } else if layout.contentEnd > bounds.upperBound {
            shift = bounds.upperBound - layout.contentEnd
        }
        guard shift != 0 else { return layout }
        return DockLayoutResult(starts: layout.starts.map { $0 + shift }, lengths: layout.lengths,
                                contentStart: layout.contentStart + shift, contentEnd: layout.contentEnd + shift)
    }

    /// Index of the slot under `p` (using cells that include half the spacing on each side), or nil.
    public static func slotIndex(at p: Double, in layout: DockLayoutResult, spacing: Double) -> Int? {
        for i in layout.starts.indices {
            let a = layout.starts[i] - spacing / 2, b = layout.starts[i] + layout.lengths[i] + spacing / 2
            if p >= a && p < b { return i }
        }
        return nil
    }

    /// Insertion position (0...count) for a drop at `p`: before the first slot whose centre is past `p`.
    public static func insertionIndex(at p: Double, centers: [Double]) -> Int {
        for (i, c) in centers.enumerated() where p < c { return i }
        return centers.count
    }

    /// Icon size that fits `slots` into `available` (scaling everything proportionally), capped at `iconSize`.
    public static func fittedIconSize(iconSize: Double, naturalLength: Double, available: Double, minimum: Double = 16) -> Double {
        guard naturalLength > available, naturalLength > 0 else { return iconSize }
        return max(minimum, iconSize * available / naturalLength)
    }
}

/// AppSense: profiles linked to apps activate while one of those apps is frontmost, and the
/// manually chosen profile returns when you switch to an app that isn't linked.
public struct DockAppSense: Equatable, Sendable {
    /// The profile the user picked (menu bar, Control Center, shortcut).
    public var manualProfile: String?
    /// The profile currently activated by AppSense, if any.
    public var senseProfile: String?

    public init(manualProfile: String? = nil, senseProfile: String? = nil) {
        self.manualProfile = manualProfile
        self.senseProfile = senseProfile
    }

    public var activeProfile: String? { senseProfile ?? manualProfile }

    /// The user explicitly picks a profile: it becomes the manual one and AppSense steps back.
    public mutating func choose(_ profile: String) {
        manualProfile = profile
        senseProfile = nil
    }

    /// Call when the frontmost app changes. `links` maps profile IDs to their linked bundle IDs,
    /// in priority order. Returns true if the active profile changed.
    @discardableResult
    public mutating func frontmostChanged(to bundleID: String?, links: [(profile: String, bundleIDs: [String])]) -> Bool {
        let before = activeProfile
        if let bundleID, let match = links.first(where: { $0.bundleIDs.contains(bundleID) }) {
            senseProfile = match.profile == manualProfile ? nil : match.profile
        } else {
            senseProfile = nil
        }
        return before != activeProfile
    }
}
