import AppKit
import SwiftUI

/// One thing drawn on the dock.
struct DockEntry: Identifiable, Equatable {
    enum Kind: Equatable {
        case item(DockSection)
        case running
        case sectionSeparator
        case widgets(leading: Bool)
        case profileButton
    }

    let id: String
    let kind: Kind
    var item: DockItem?
    /// Running instance for apps (pinned or not).
    var app: NSRunningApplication?
    /// App bundle location (pinned apps, running apps).
    var appURL: URL?
    var title: String
    var widgets: [DockWidgetInstance] = []
    var isFrontmost = false
    var isHidden = false
    /// Members of an app group that are running.
    var groupRunning = false
    var badge: String?

    var isApp: Bool { app != nil || item?.kind == .app }
    var isRunning: Bool { app != nil || groupRunning }
    var itemKind: DockItem.Kind? { item?.kind }

    /// Entries that can be dragged to reorder / remove.
    var isDraggable: Bool {
        switch kind {
        case .item: return true
        case .running: return true
        default: return false
        }
    }

    var isWidgets: Bool { if case .widgets = kind { return true }; return false }

    /// Entries that take part in magnification.
    var magnifies: Bool {
        switch kind {
        case .running, .profileButton: return true
        case .item:
            switch item?.kind {
            case .separator, .spacer, .flexibleSpacer, .none: return false
            default: return true
            }
        case .sectionSeparator, .widgets: return false
        }
    }

    /// Shows a name label / preview on hover.
    var isHoverable: Bool { magnifies }

    static func == (a: DockEntry, b: DockEntry) -> Bool {
        a.id == b.id && a.kind == b.kind && a.item == b.item && a.app?.processIdentifier == b.app?.processIdentifier
            && a.appURL == b.appURL && a.title == b.title && a.widgets == b.widgets && a.isFrontmost == b.isFrontmost
            && a.isHidden == b.isHidden && a.groupRunning == b.groupRunning && a.badge == b.badge
    }
}

/// Per-frame geometry, published to SwiftUI at display refresh rate while animating.
struct DockFrame: Equatable {
    /// Icon box for each entry in view coordinates (flipped, top-left origin); `.null` when hidden.
    var rects: [CGRect] = []
    var scales: [CGFloat] = []
    /// Running indicator positions (view coordinates).
    var indicators: [CGPoint] = []
    var background: CGRect = .zero
    var hovered: Int?
    var hideProgress: CGFloat = 0
    var dropTarget: Int?
    var pressed: Int?
}

/// Model behind one display's dock: resolves entries, runs the magnification / bounce / auto-hide
/// springs and lays everything out. The window controller feeds it pointer and drag state.
@MainActor
final class DockViewModel: ObservableObject {
    let screenID: String
    @Published private(set) var entries: [DockEntry] = []
    @Published private(set) var frame = DockFrame()
    @Published private(set) var edge: ScreenEdge = .bottom
    @Published private(set) var settings = DockStores.settings.value
    @Published private(set) var viewSize: CGSize = .zero
    @Published var widgetPages: [String: Int] = [:]
    @Published private(set) var showLabel = false

    private(set) var profileID: UUID?
    /// Effective icon size (shrinks when the dock wouldn't fit).
    private(set) var iconSize: CGFloat = 54

    // Interaction state (set by the window controller).
    var pointer: CGPoint?
    var pointerInside = false
    var hideTarget: Double = 0
    var menuOpen = false
    var draggingEntryID: String?
    /// Insertion position (index into `dropOrder`) for a pending drop, shows a gap.
    var dropGap: Int?
    var dropTargetEntry: Int?
    var pressedEntry: Int?

    /// Entry indices in order, excluding the dragged entry (drop indices refer to this list).
    private(set) var dropOrder: [Int] = []
    /// Base (unmagnified, gap-free) centres for `dropOrder`, on the main axis.
    private(set) var dropCenters: [Double] = []

    private var springs: [String: DockSpring] = [:]
    private var hideSpring = DockSpring(value: 0, stiffness: 260, dampingRatio: 1)
    private struct Bounce { var start: CFTimeInterval; var app: NSRunningApplication?; var deadline: CFTimeInterval; var end: CFTimeInterval? }
    private var bounces: [String: Bounce] = [:]
    private var lastTick: CFTimeInterval = 0
    private var lastPointerMain: Double?
    /// Called when the hovered entry changes (for previews / labels).
    var onHoverChange: ((Int?) -> Void)?
    /// Called when a widget is clicked (opens its expanded view).
    var onWidgetTap: ((DockEntry, DockWidgetInstance) -> Void)?
    private var lastHovered: Int?

    init(screenID: String) {
        self.screenID = screenID
    }

    // MARK: Geometry helpers

    var isVertical: Bool { edge.isVertical }
    var mainLength: CGFloat { isVertical ? viewSize.height : viewSize.width }
    var crossLength: CGFloat { isVertical ? viewSize.width : viewSize.height }
    var inset: CGFloat { settings.layout == .floating ? CGFloat(settings.edgeInset) : 0 }
    var padding: CGFloat { CGFloat(settings.padding) * iconSize / CGFloat(max(settings.iconSize, 1)) }
    var spacing: CGFloat { CGFloat(settings.spacing) * iconSize / CGFloat(max(settings.iconSize, 1)) }
    var thickness: CGFloat { iconSize + 2 * padding }
    var maxScale: CGFloat { max(1, CGFloat(settings.magnifiedSize) / CGFloat(max(settings.iconSize, 1))) }

    /// Space needed beyond the dock for magnified icons and the hover label.
    static func headroom(_ s: DockSettings, vertical: Bool) -> CGFloat {
        let growth = s.magnification == .off ? 0 : max(0, s.magnifiedSize - s.iconSize)
        let bounce = s.iconSize * 0.5
        let label: CGFloat = vertical ? 220 : 40
        return CGFloat(max(growth, bounce)) + label + 8
    }

    static func crossSize(_ s: DockSettings, vertical: Bool) -> CGFloat {
        let inset = s.layout == .floating ? s.edgeInset : 0
        return CGFloat(inset + s.iconSize + 2 * s.padding) + headroom(s, vertical: vertical)
    }

    func mainCoordinate(_ p: CGPoint) -> CGFloat { isVertical ? p.y : p.x }

    func crossFromEdge(_ p: CGPoint) -> CGFloat {
        switch edge {
        case .bottom: return viewSize.height - p.y
        case .top: return p.y
        case .left: return p.x
        case .right: return viewSize.width - p.x
        }
    }

    /// Rect in view coordinates from main-axis start/length and distance from the screen edge.
    func rect(main: CGFloat, length: CGFloat, cross: CGFloat, thickness t: CGFloat) -> CGRect {
        switch edge {
        case .bottom: return CGRect(x: main, y: viewSize.height - cross - t, width: length, height: t)
        case .top: return CGRect(x: main, y: cross, width: length, height: t)
        case .left: return CGRect(x: cross, y: main, width: t, height: length)
        case .right: return CGRect(x: viewSize.width - cross - t, y: main, width: t, height: length)
        }
    }

    func point(main: CGFloat, cross: CGFloat) -> CGPoint {
        switch edge {
        case .bottom: return CGPoint(x: main, y: viewSize.height - cross)
        case .top: return CGPoint(x: main, y: cross)
        case .left: return CGPoint(x: cross, y: main)
        case .right: return CGPoint(x: viewSize.width - cross, y: main)
        }
    }

    // MARK: Configuration

    func configure(settings: DockSettings, edge: ScreenEdge, viewSize: CGSize) {
        if self.settings != settings { self.settings = settings }
        if self.edge != edge { self.edge = edge }
        if self.viewSize != viewSize { self.viewSize = viewSize }
        if settings.magnification == .off { for k in springs.keys { springs[k]?.snap(to: 1) } }
        requestTick()
    }

    func setEntries(_ new: [DockEntry], profileID: UUID?) {
        self.profileID = profileID
        if new != entries {
            entries = new
            let ids = Set(new.map(\.id))
            springs = springs.filter { ids.contains($0.key) }
            if let d = draggingEntryID, !ids.contains(d) { draggingEntryID = nil }
            // Keep `frame` in step with `entries` so hit-testing never sees stale indices.
            _ = tick(now: CACurrentMediaTime())
        }
        requestTick()
    }

    func updateBadges(_ badges: [String: String]) {
        var changed = entries
        for i in changed.indices {
            let key = changed[i].appURL?.standardizedFileURL.path
            changed[i].badge = settings.showBadges ? key.flatMap { badges[$0] } : nil
        }
        if changed != entries { entries = changed }
    }

    // MARK: Bounce

    func startBounce(entryID: String, app: NSRunningApplication?) {
        guard settings.bounceOnLaunch, !Appearance.current.reduceMotion else { return }
        let now = CACurrentMediaTime()
        if bounces[entryID] == nil { bounces[entryID] = Bounce(start: now, app: app, deadline: now + 12, end: nil) }
        requestTick()
    }

    private let bouncePeriod: CFTimeInterval = 0.62

    private func bounceOffset(_ id: String, entry: DockEntry, now: CFTimeInterval) -> CGFloat {
        guard var b = bounces[id] else { return 0 }
        let t = now - b.start
        if b.end == nil {
            let app = entry.app ?? b.app
            let launched = app.map { $0.isFinishedLaunching || $0.isTerminated } ?? false
            if (launched && t >= bouncePeriod) || now > b.deadline {
                // Finish the bounce in progress, then stop.
                b.end = b.start + (t / bouncePeriod).rounded(.up) * bouncePeriod
                bounces[id] = b
            }
        }
        if let end = b.end, now >= end {
            bounces[id] = nil
            return 0
        }
        let phase = t.truncatingRemainder(dividingBy: bouncePeriod)
        return CGFloat(sin(Double.pi * phase / bouncePeriod)) * iconSize * 0.5
    }

    // MARK: Tick

    /// Set by the container view; un-pauses the display link.
    var requestTick: () -> Void = {}

    /// Advances animations and recomputes layout. Returns true while more frames are needed.
    func tick(now: CFTimeInterval) -> Bool {
        let dt = lastTick == 0 ? 1.0 / 60 : min(0.05, now - lastTick)
        lastTick = now
        let reduceMotion = Appearance.current.reduceMotion
        guard viewSize.width > 0, viewSize.height > 0 else { return false }

        // --- Base slots
        let configuredIcon = CGFloat(settings.iconSize)
        iconSize = configuredIcon
        let fill = settings.layout == .edgeToEdge
        var order: [Int] = []
        for i in entries.indices where entries[i].id != draggingEntryID { order.append(i) }

        func slots(icon: CGFloat) -> [DockSlot] {
            order.map { slot(for: entries[$0], icon: icon, fill: fill) }
        }
        var natural = DockLayoutEngine.naturalLength(slots(icon: configuredIcon), spacing: Double(spacing))
        let available = Double(mainLength - 2 * (padding + inset) - 24)
        if natural > available {
            iconSize = CGFloat(DockLayoutEngine.fittedIconSize(iconSize: Double(configuredIcon), naturalLength: natural,
                                                               available: available))
            natural = DockLayoutEngine.naturalLength(slots(icon: iconSize), spacing: Double(spacing))
        }
        let baseSlots = slots(icon: iconSize)
        let sp = Double(spacing)
        let fillRange: ClosedRange<Double> = Double(padding + 4)...Double(mainLength - padding - 4)
        let origin = (Double(mainLength) - natural) / 2

        // Gap-free layout for drop index computation.
        let plain = DockLayoutEngine.baseLayout(baseSlots, spacing: sp, origin: origin, fill: fill ? fillRange : nil)
        dropOrder = order
        dropCenters = plain.centers

        // Layout with an insertion gap.
        var layoutSlots = baseSlots
        var slotEntry: [Int?] = order.map { $0 }
        if let g = dropGap {
            let at = min(max(0, g), layoutSlots.count)
            layoutSlots.insert(DockSlot(length: Double(iconSize), magnifies: false), at: at)
            slotEntry.insert(nil, at: at)
        }
        let gapNatural = DockLayoutEngine.naturalLength(layoutSlots, spacing: sp)
        let base = DockLayoutEngine.baseLayout(layoutSlots, spacing: sp, origin: (Double(mainLength) - gapNatural) / 2,
                                               fill: fill ? fillRange : nil)

        // --- Hide spring
        hideSpring.target = hideTarget
        if reduceMotion { hideSpring.snap(to: hideTarget) } else { hideSpring.step(dt) }
        let hide = CGFloat(hideSpring.value)

        // --- Magnification
        let mode = settings.magnification
        let pointerMain: Double? = (pointerInside && draggingEntryID == nil && dropGap == nil && hide < 0.3)
            ? pointer.map { Double(mainCoordinate($0)) } : nil
        let hoveredSlot: Int? = pointerMain.flatMap { DockLayoutEngine.slotIndex(at: $0, in: base, spacing: sp) }
        let targets = DockMagnifier.targetScales(centers: base.centers, magnifies: layoutSlots.map(\.magnifies),
                                                 pointer: pointerMain, hovered: hoveredSlot,
                                                 iconSize: Double(iconSize), maxScale: Double(maxScale),
                                                 reach: settings.waveReach, mode: mode)
        var scales = Array(repeating: 1.0, count: layoutSlots.count)
        var animating = false
        for (s, entryIndex) in slotEntry.enumerated() {
            guard let e = entryIndex else { continue }
            let id = entries[e].id
            var spring = springs[id] ?? DockSpring(value: 1)
            spring.target = targets[s]
            if mode == .bounce {
                spring.stiffness = 340; spring.dampingRatio = 0.42
            } else {
                spring.stiffness = 420; spring.dampingRatio = 1
            }
            if reduceMotion { spring.snap(to: targets[s]) } else { spring.step(dt) }
            if !spring.isSettled { animating = true }
            springs[id] = spring
            scales[s] = spring.value
        }
        // Keep anchoring on the last pointer position while icons shrink back, so nothing jumps.
        if let pointerMain { lastPointerMain = pointerMain }
        var laidOut = mode.affectsLayout
            ? DockLayoutEngine.magnify(base, scales: scales, pointer: pointerMain ?? lastPointerMain, spacing: sp)
            : base
        let margin = Double(padding + 4)
        let room = Double(mainLength) - 2 * margin
        if mode.affectsLayout, laidOut.contentEnd - laidOut.contentStart > room {
            // Not enough room for the full effect: damp the growth so the dock still fits.
            let baseLength = base.contentEnd - base.contentStart
            let grownLength = laidOut.contentEnd - laidOut.contentStart
            let factor = max(0, min(1, (room - baseLength) / max(grownLength - baseLength, 0.001)))
            scales = scales.map { 1 + ($0 - 1) * factor }
            laidOut = DockLayoutEngine.magnify(base, scales: scales, pointer: pointerMain ?? lastPointerMain, spacing: sp)
        }
        // Never let a magnified dock run off the screen's ends.
        laidOut = DockLayoutEngine.clamp(laidOut, to: margin...max(margin, Double(mainLength) - margin))

        // --- Rects
        let hideShift = hide * (inset + thickness + 6)
        let iconCross = inset + padding - hideShift
        var rects = Array(repeating: CGRect.null, count: entries.count)
        var rectScales = Array(repeating: CGFloat(1), count: entries.count)
        var indicators = Array(repeating: CGPoint.zero, count: entries.count)
        var bouncing = false
        for (s, entryIndex) in slotEntry.enumerated() {
            guard let e = entryIndex else { continue }
            let entry = entries[e]
            let scale = CGFloat(scales[s])
            var start = CGFloat(laidOut.starts[s])
            var length = CGFloat(laidOut.lengths[s])
            if entry.magnifies && !mode.affectsLayout {
                // Pop in place, centred on the slot.
                let mid = start + length / 2
                length = CGFloat(base.lengths[s]) * scale
                start = mid - length / 2
            }
            let thick = entry.magnifies ? iconSize * scale : iconSize
            var lift: CGFloat = 0
            if bounces[entry.id] != nil {
                lift = bounceOffset(entry.id, entry: entry, now: now)
                if bounces[entry.id] != nil { bouncing = true }
            }
            rects[e] = rect(main: start, length: length, cross: iconCross + lift, thickness: thick)
            rectScales[e] = scale
            indicators[e] = point(main: CGFloat(laidOut.center(s)), cross: inset + max(2.5, padding * 0.38) - hideShift)
        }

        // --- Background
        var bgStart: CGFloat, bgEnd: CGFloat
        if fill {
            bgStart = 0; bgEnd = mainLength
        } else if layoutSlots.isEmpty {
            let mid = mainLength / 2
            bgStart = mid - iconSize; bgEnd = mid + iconSize
        } else {
            bgStart = CGFloat(laidOut.contentStart) - padding
            bgEnd = CGFloat(laidOut.contentEnd) + padding
        }
        let background = rect(main: bgStart, length: bgEnd - bgStart, cross: inset - hideShift, thickness: thickness)

        var hovered: Int? = nil
        if let hs = hoveredSlot, hs < slotEntry.count, let e = slotEntry[hs], entries[e].isHoverable { hovered = e }

        let newFrame = DockFrame(rects: rects, scales: rectScales, indicators: indicators, background: background,
                                 hovered: hovered, hideProgress: hide, dropTarget: dropTargetEntry, pressed: pressedEntry)
        if newFrame != frame { frame = newFrame }
        if hovered != lastHovered {
            lastHovered = hovered
            onHoverChange?(hovered)
        }
        let labelVisible = hovered != nil && settings.showLabels && hide < 0.2 && !menuOpen
            && !DockPopover.shared.isVisible && !(Services.previews?.isVisible ?? false)
        if labelVisible != showLabel { showLabel = labelVisible }

        return animating || bouncing || !hideSpring.isSettled
    }

    private func slot(for entry: DockEntry, icon: CGFloat, fill: Bool) -> DockSlot {
        switch entry.kind {
        case .running, .profileButton:
            return DockSlot(length: Double(icon))
        case .sectionSeparator:
            return DockSlot(length: settings.showSeparators ? Double(max(7, icon * 0.18)) : 0, magnifies: false)
        case .widgets:
            let units = entry.widgets.map { $0.size.units }.max() ?? 1
            return DockSlot(length: Double(units * icon + (units - 1) * spacing), magnifies: false)
        case .item:
            switch entry.item?.kind {
            case .separator:
                return DockSlot(length: settings.showSeparators ? Double(max(7, icon * 0.18)) : 0, magnifies: false)
            case .spacer:
                return DockSlot(length: Double(icon) * (entry.item?.width ?? 0.5), magnifies: false)
            case .flexibleSpacer:
                return DockSlot(length: fill ? 0 : Double(icon) * 0.5, isFlexible: fill, magnifies: false)
            default:
                return DockSlot(length: Double(icon))
            }
        }
    }

    // MARK: Queries

    /// Entry index under a view point (using drawn rects, generous across the cross axis).
    func entryIndex(at p: CGPoint) -> Int? {
        let main = mainCoordinate(p)
        var best: Int?
        for (i, r) in frame.rects.enumerated() where i < entries.count && !r.isNull {
            let a = isVertical ? r.minY : r.minX, b = isVertical ? r.maxY : r.maxX
            guard main >= a - spacing / 2, main < b + spacing / 2 else { continue }
            let cross = crossFromEdge(p)
            let maxCross = (isVertical ? r.width : r.height) + inset + padding * 2 + 8
            if cross >= -2 && cross <= maxCross { best = i; break }
        }
        return best
    }

    /// The dock's interactive area in view coordinates: the background plus magnified icons.
    var interactiveRect: CGRect {
        guard frame.hideProgress < 0.5 else { return .null }
        var r = frame.background
        if pointerInside || dropGap != nil {
            for rect in frame.rects where !rect.isNull { r = r.union(rect) }
            r = r.insetBy(dx: -2, dy: -2)
        }
        // Reach the screen edge so the pointer at the very edge still counts.
        let edgeRect = rect(main: isVertical ? r.minY : r.minX, length: isVertical ? r.height : r.width, cross: 0, thickness: 1)
        return r.union(edgeRect)
    }

    /// Insertion index into `dropOrder` for a drop at `p`.
    func insertionIndex(at p: CGPoint) -> Int {
        DockLayoutEngine.insertionIndex(at: Double(mainCoordinate(p)), centers: dropCenters)
    }

    /// Profile location for an insertion index into `dropOrder`.
    func location(forInsertion k: Int) -> DockLocation {
        var j = min(k, dropOrder.count) - 1
        while j >= 0 {
            let entry = entries[dropOrder[j]]
            switch entry.kind {
            case .item(let section):
                guard let item = entry.item, let profile = DockProfileManager.shared.profile(profileID) else { return DockLocation(section: section, index: 0) }
                let list = section == .items ? profile.items : profile.others
                let filtered = list.filter { $0.id.uuidString != draggingItemID }
                let idx = filtered.firstIndex { $0.id == item.id } ?? (filtered.count - 1)
                return DockLocation(section: section, index: idx + 1)
            case .sectionSeparator:
                return DockLocation(section: .others, index: 0)
            case .running:
                let count = DockProfileManager.shared.profile(profileID)?.items.filter { $0.id.uuidString != draggingItemID }.count ?? 0
                return DockLocation(section: .items, index: count)
            case .widgets, .profileButton:
                j -= 1
            }
        }
        return DockLocation(section: .items, index: 0)
    }

    private var draggingItemID: String? {
        guard let d = draggingEntryID, let e = entries.first(where: { $0.id == d }) else { return nil }
        return e.item?.id.uuidString
    }
}
