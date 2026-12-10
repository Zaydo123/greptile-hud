import AppKit
import ApplicationServices
import Combine

/// Mouse and trackpad gestures on the system Dock, the menu bar and window title bars, plus
/// Dock locking. Everything runs from the shared event tap and bails out early on events it
/// doesn't care about (mouse moves arrive here too).
@MainActor
final class GestureController {
    /// What a trackpad gesture started over; decided once at `began` so the whole gesture
    /// (including momentum) goes to the same place.
    private enum Surface {
        case dockIcon(NSRunningApplication)
        case menuBar(screenID: CGDirectDisplayID)
        case titleBar(GestureTitleBarTarget)
    }

    private var tapID: UUID?
    private var swipe = GestureSwipeRecognizer(threshold: 40)
    private var pinch = GesturePinchRecognizer(threshold: 0.25)
    private var scrollSurface: Surface?
    private var pinchSurface: Surface?
    private var swallowMomentum = false
    private var swallowedMouseUps: Set<UInt32> = []
    private var lastWheelAction: TimeInterval = 0

    private var dockItemsCache: (items: [NativeDockObserver.Item], time: TimeInterval) = ([], 0)
    private var dockEdgeCache: (edge: ScreenEdge, time: TimeInterval) = (.bottom, -100)
    private struct ScreenBox { let ax: CGRect; let id: String }
    private var screenBoxes: [ScreenBox] = []
    private var screenToken: NSObjectProtocol?

    /// Windows minimized by the menu-bar swipe-down, per display, newest batch last.
    private var menuBarBatches: [CGDirectDisplayID: [[WindowInfo]]] = [:]
    /// Frozen MRU app order while the user swipes repeatedly through apps.
    private var appCycle: (order: [pid_t], index: Int, time: TimeInterval)?

    private var settings: GestureSettings { SwitcherStores.gestures.value }

    func start() {
        guard tapID == nil else { return }
        tapID = InputTap.shared.addHandler(priority: 10) { [weak self] type, event in
            self?.handle(type, event) ?? false
        }
        refreshScreens()
        screenToken = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                             object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshScreens() }
        }
    }

    func stop() {
        if let tapID { InputTap.shared.removeHandler(tapID) }
        tapID = nil
        if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
        screenToken = nil
    }

    // MARK: Dispatch

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            if settings.dockLock { lockDock(event) }
            return false
        case .rightMouseDown:
            return settings.dockCommandRightClickQuit && dockRightClick(event)
        case .leftMouseDown:
            return settings.dockClickToMinimize && dockClick(event)
        case .rightMouseUp, .leftMouseUp:
            return swallowedMouseUps.remove(type.rawValue) != nil
        case .scrollWheel:
            return scroll(event)
        default:
            if type == InputTap.magnifyType { return magnify(event) }
            return false
        }
    }

    // MARK: Dock icon clicks

    private func dockRightClick(_ event: CGEvent) -> Bool {
        let flags = event.modifierFlags.shortcutRelevant
        guard flags.contains(.command), !flags.contains(.control), !flags.contains(.shift) else { return false }
        guard let app = dockApp(at: event.location, fresh: true) else { return false }
        let force = flags.contains(.option)
        swallowedMouseUps.insert(CGEventType.rightMouseUp.rawValue)
        DispatchQueue.main.async { WindowManager.shared.quit(app, force: force) }
        return true
    }

    /// Clicking the frontmost app's icon while it has visible windows tucks them away.
    private func dockClick(_ event: CGEvent) -> Bool {
        guard event.modifierFlags.shortcutRelevant.isEmpty,
              event.getIntegerValueField(.mouseEventClickState) <= 1,
              let app = dockApp(at: event.location, fresh: true),
              app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier,
              !app.isHidden else { return false }
        let visible = WindowManager.shared.windows(for: app, includeMinimized: false, includeOtherSpaces: false)
            .filter { $0.isOnScreen && !$0.isMinimized }
        guard !visible.isEmpty else { return false }
        swallowedMouseUps.insert(CGEventType.leftMouseUp.rawValue)
        let action = settings.dockClickAction
        DispatchQueue.main.async {
            switch action {
            case .hide: WindowManager.shared.hide(app)
            case .minimize: for w in visible { WindowManager.shared.setMinimized(w, true) }
            }
        }
        return true
    }

    // MARK: Scroll / swipe

    private func scroll(_ cg: CGEvent) -> Bool {
        let s = settings
        guard s.dockScrollWheel || s.dockTrackpadSwipe || s.menuBarGestures || s.titleBarGestures else { return false }
        guard let e = NSEvent(cgEvent: cg) else { return false }

        // Momentum after a gesture we handled belongs to us too.
        if !e.momentumPhase.isEmpty {
            guard swallowMomentum else { return false }
            if e.momentumPhase.contains(.ended) || e.momentumPhase.contains(.cancelled) { swallowMomentum = false }
            return true
        }

        // Classic mouse wheel: no phases, line-based deltas.
        if e.phase.isEmpty {
            guard s.dockScrollWheel, !e.hasPreciseScrollingDeltas else { return false }
            return dockWheel(e, location: cg.location)
        }

        let inverted = e.isDirectionInvertedFromDevice
        let dx = Double(inverted ? e.scrollingDeltaX : -e.scrollingDeltaX)   // + = fingers moved right
        let dy = Double(inverted ? e.scrollingDeltaY : -e.scrollingDeltaY)   // + = fingers moved down
        let time = e.timestamp

        if e.phase.contains(.mayBegin) {
            _ = swipe.feed(.mayBegin, time: time)
            return false
        }
        if e.phase.contains(.began) {
            swallowMomentum = false
            scrollSurface = surface(at: cg.location, forPinch: false)
            guard scrollSurface != nil else { swipe.reset(); return false }
            if let event = swipe.feed(.began, dx: dx, dy: dy, time: time) { fire(event) }
            return true
        }
        guard scrollSurface != nil else {
            // A two-finger touch-and-lift that never scrolled: maybe a double tap on a title bar.
            if e.phase.contains(.cancelled), s.titleBarGestures,
               swipe.feed(.cancelled, time: time) == .doubleTap,
               let target = titleBarTarget(at: cg.location) {
                DispatchQueue.main.async { Self.perform(.doubleTap, on: target) }
            }
            return false
        }
        if e.phase.contains(.changed) {
            if let event = swipe.feed(.changed, dx: dx, dy: dy, time: time) { fire(event) }
        } else if e.phase.contains(.ended) {
            if let event = swipe.feed(.ended, dx: dx, dy: dy, time: time) { fire(event) }
            scrollSurface = nil
            swallowMomentum = true
        } else if e.phase.contains(.cancelled) {
            _ = swipe.feed(.cancelled, time: time)
            scrollSurface = nil
        }
        return true
    }

    private func fire(_ event: GestureSwipeRecognizer.Event) {
        guard case .swipe(let direction) = event, let surface = scrollSurface else { return }
        DispatchQueue.main.async { [weak self] in self?.perform(direction, on: surface) }
    }

    private func surface(at axPoint: CGPoint, forPinch: Bool) -> Surface? {
        let s = settings
        if forPinch ? s.dockPinchToQuit : s.dockTrackpadSwipe, let app = dockApp(at: axPoint, fresh: false) {
            return .dockIcon(app)
        }
        if !forPinch, s.menuBarGestures, let screen = menuBarScreen(at: axPoint) {
            return .menuBar(screenID: screen.displayID)
        }
        if s.titleBarGestures, let target = titleBarTarget(at: axPoint) {
            return .titleBar(target)
        }
        return nil
    }

    private func perform(_ direction: GestureSwipeDirection, on surface: Surface) {
        switch surface {
        case .dockIcon(let app):
            switch direction {
            case .down: WindowManager.shared.minimizeFrontWindow(of: app)
            case .up: WindowManager.shared.restoreLastMinimized(of: app)
            case .left, .right: break
            }
        case .menuBar(let displayID):
            switch direction {
            case .left: cycleApps(forward: false)
            case .right: cycleApps(forward: true)
            case .down: minimizeDisplay(displayID)
            case .up: restoreDisplay(displayID)
            }
        case .titleBar(let target):
            let gesture: GestureTitleBarAction
            switch direction {
            case .down: gesture = .swipeDown
            case .up: gesture = .swipeUp
            case .left: gesture = .swipeLeft
            case .right: gesture = .swipeRight
            }
            Self.perform(gesture, on: target)
        }
    }

    /// Mouse wheel over a Dock icon: up = bring the app forward (unhiding it), down = hide it.
    private func dockWheel(_ e: NSEvent, location: CGPoint) -> Bool {
        guard let app = dockApp(at: location, fresh: false) else { return false }
        let dy = e.scrollingDeltaY
        guard dy != 0 else { return true }
        let wheelUp = e.isDirectionInvertedFromDevice ? dy < 0 : dy > 0
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastWheelAction > 0.35 {
            lastWheelAction = now
            DispatchQueue.main.async {
                if wheelUp { WindowManager.shared.activate(app) } else { WindowManager.shared.hide(app) }
            }
        }
        return true
    }

    // MARK: Pinch

    private func magnify(_ cg: CGEvent) -> Bool {
        let s = settings
        guard s.dockPinchToQuit || s.titleBarGestures, let e = NSEvent(cgEvent: cg), e.type == .magnify else { return false }
        let m = Double(e.magnification)
        if e.phase.contains(.began) {
            pinchSurface = surface(at: cg.location, forPinch: true)
            guard pinchSurface != nil else { return false }
            if let event = pinch.feed(.began, magnification: m) { firePinch(event) }
            return true
        }
        guard pinchSurface != nil else { return false }
        if e.phase.contains(.changed) {
            if let event = pinch.feed(.changed, magnification: m) { firePinch(event) }
        } else if e.phase.contains(.ended) {
            if let event = pinch.feed(.ended, magnification: m) { firePinch(event) }
            pinchSurface = nil
        } else if e.phase.contains(.cancelled) {
            _ = pinch.feed(.cancelled, magnification: m)
            pinchSurface = nil
        }
        return true
    }

    private func firePinch(_ event: GesturePinchRecognizer.Event) {
        guard let surface = pinchSurface else { return }
        DispatchQueue.main.async {
            switch surface {
            case .dockIcon(let app):
                if event == .pinchIn { WindowManager.shared.quit(app) }
            case .titleBar(let target):
                Self.perform(event == .pinchIn ? .pinchIn : .pinchOut, on: target)
            case .menuBar:
                break
            }
        }
    }

    // MARK: Title bars

    private func titleBarTarget(at axPoint: CGPoint) -> GestureTitleBarTarget? {
        GestureTitleBarTarget.find(at: axPoint, titleBarHeight: CGFloat(settings.titleBarHeight))
    }

    private static func perform(_ action: GestureTitleBarAction, on target: GestureTitleBarTarget) {
        guard let app = NSRunningApplication(processIdentifier: target.pid) else { return }
        let wm = WindowManager.shared
        guard let w = wm.windows(for: app, includeOtherSpaces: false).first(where: { $0.id == target.windowID }) else { return }
        switch action {
        case .swipeDown: wm.setMinimized(w, true)
        case .swipeUp: wm.tile(w, .maximize)
        case .swipeLeft: wm.tile(w, .leftHalf)
        case .swipeRight: wm.tile(w, .rightHalf)
        case .doubleTap: wm.tile(w, .center)
        case .pinchIn: wm.close(w)
        case .pinchOut: wm.toggleFullscreen(w)
        }
    }

    // MARK: Menu bar

    private func menuBarScreen(at axPoint: CGPoint) -> NSScreen? {
        let p = Geometry.axToCocoa(axPoint)
        // Upper-inclusive lookup: the top pixel row converts to exactly `frame.maxY`.
        guard let screen = NSScreen.screens.first(where: {
            p.x >= $0.frame.minX && p.x < $0.frame.maxX && p.y > $0.frame.minY && p.y <= $0.frame.maxY
        }) else { return nil }
        var height = screen.frame.maxY - screen.visibleFrame.maxY
        if height < 1 { height = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness) }  // auto-hidden menu bar
        return p.y >= screen.frame.maxY - height - 1 ? screen : nil
    }

    private func cycleApps(forward: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        var order: [pid_t]
        var index: Int
        if let c = appCycle, now - c.time < 2.5 {
            order = c.order
            index = c.index
        } else {
            order = []
            var seen = Set<pid_t>()
            if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != getpid() {
                order.append(front); seen.insert(front)
            }
            let wins = WindowFilters.apply(WindowManager.shared.allWindows(scope: .all, includeMinimized: true, includeHiddenApps: true))
            for w in wins where seen.insert(w.pid).inserted { order.append(w.pid) }
            index = 0
        }
        guard order.count > 1 else { return }
        index = (index + (forward ? 1 : -1) + order.count) % order.count
        appCycle = (order, index, now)
        if let app = NSRunningApplication(processIdentifier: order[index]), !app.isTerminated {
            WindowManager.shared.activate(app)
        }
    }

    private func minimizeDisplay(_ displayID: CGDirectDisplayID) {
        let wins = WindowFilters.apply(WindowManager.shared.allWindows(scope: .all, includeMinimized: false, includeHiddenApps: false))
            .filter { $0.isOnScreen && !$0.isFullscreen && $0.screen?.displayID == displayID }
        guard !wins.isEmpty else { return }
        for w in wins { WindowManager.shared.setMinimized(w, true) }
        menuBarBatches[displayID, default: []].append(wins)
    }

    private func restoreDisplay(_ displayID: CGDirectDisplayID) {
        guard let batch = menuBarBatches[displayID]?.popLast() else { return }
        // Restore least-recent first so the most recent window ends up on top.
        for w in batch.reversed() { WindowManager.shared.setMinimized(w, false) }
        if let top = batch.first {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { WindowManager.shared.focus(top) }
        }
    }

    // MARK: Dock hit testing

    private var dockEdge: ScreenEdge {
        let now = ProcessInfo.processInfo.systemUptime
        if now - dockEdgeCache.time > 3 { dockEdgeCache = (NativeDockObserver.shared.edge, now) }
        return dockEdgeCache.edge
    }

    /// Cheap pre-filter: is the point within reach of the Dock's screen edge?
    private func isOverDockRegion(_ axPoint: CGPoint) -> Bool {
        let p = Geometry.axToCocoa(axPoint)
        guard let screen = NSScreen.screens.first(where: {
            p.x >= $0.frame.minX && p.x <= $0.frame.maxX && p.y >= $0.frame.minY && p.y <= $0.frame.maxY
        }) else { return false }
        let band: CGFloat = 300
        switch dockEdge {
        case .bottom, .top: return p.y - screen.frame.minY < band
        case .left: return p.x - screen.frame.minX < band
        case .right: return screen.frame.maxX - p.x < band
        }
    }

    /// Running app whose system Dock icon is under the point (AX coordinates).
    private func dockApp(at axPoint: CGPoint, fresh: Bool) -> NSRunningApplication? {
        guard isOverDockRegion(axPoint) else { return nil }
        let p = Geometry.axToCocoa(axPoint)
        let observer = NativeDockObserver.shared
        if let hovered = observer.hovered, hovered.frame.insetBy(dx: -2, dy: -2).contains(p) {
            return hovered.runningApp
        }
        let item: NativeDockObserver.Item?
        if fresh {
            item = observer.item(atCocoaPoint: p)
        } else {
            let now = ProcessInfo.processInfo.systemUptime
            if now - dockItemsCache.time > 1 { dockItemsCache = (observer.items(), now) }
            item = dockItemsCache.items.first { $0.frame.insetBy(dx: -2, dy: -2).contains(p) }
        }
        return item?.runningApp
    }

    // MARK: Dock locking

    private func refreshScreens() {
        screenBoxes = NSScreen.screens.map { ScreenBox(ax: $0.axFrame, id: $0.stableID) }
    }

    /// Keeps the pointer from pushing past the Dock edge of every display except the chosen
    /// one, which is what moves the macOS Dock between displays.
    private func lockDock(_ event: CGEvent) {
        guard screenBoxes.count > 1 else { return }
        let target = settings.dockLockDisplayID.isEmpty ? (screenBoxes.first?.id ?? "") : settings.dockLockDisplayID
        let p = event.location
        guard let current = screenBoxes.first(where: { $0.ax.contains(p) }), current.id != target else { return }
        let inset: CGFloat = 2
        let r = current.ax
        var q = p
        switch dockEdge {
        case .bottom, .top:
            let limit = r.maxY - 1 - inset
            if p.y > limit && !screenBoxes.contains(where: { $0.ax.contains(CGPoint(x: p.x, y: r.maxY + 1)) }) { q.y = limit }
        case .left:
            let limit = r.minX + inset
            if p.x < limit && !screenBoxes.contains(where: { $0.ax.contains(CGPoint(x: r.minX - 1, y: p.y)) }) { q.x = limit }
        case .right:
            let limit = r.maxX - 1 - inset
            if p.x > limit && !screenBoxes.contains(where: { $0.ax.contains(CGPoint(x: r.maxX + 1, y: p.y)) }) { q.x = limit }
        }
        guard q != p else { return }
        event.location = q
        CGWarpMouseCursorPosition(q)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}

enum GestureTitleBarAction {
    case swipeDown, swipeUp, swipeLeft, swipeRight, doubleTap, pinchIn, pinchOut
}

/// The window whose title bar is under the pointer.
struct GestureTitleBarTarget {
    let pid: pid_t
    let windowID: CGWindowID

    /// Hit-tests with Accessibility (respecting click-through overlays like the real pointer)
    /// and walks up to the owning window. Uses a short timeout so a hung app can't stall input.
    static func find(at axPoint: CGPoint, titleBarHeight: CGFloat) -> GestureTitleBarTarget? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(axPoint.x), Float(axPoint.y), &hit) == .success,
              var current = hit else { return nil }
        var window: AXUIElement?
        for _ in 0..<16 {
            if current.role == kAXWindowRole as String { window = current; break }
            if let w = current.element(kAXWindowAttribute as String) { window = w; break }
            guard let parent = current.element(kAXParentAttribute as String) else { break }
            current = parent
        }
        guard let window, let frame = window.frame,
              axPoint.y >= frame.minY, axPoint.y <= frame.minY + titleBarHeight,
              let pid = window.pid, pid != getpid(),
              NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular,
              let id = window.windowID else { return nil }
        let subrole = window.subrole ?? ""
        guard subrole == kAXStandardWindowSubrole as String || subrole == kAXDialogSubrole as String else { return nil }
        return GestureTitleBarTarget(pid: pid, windowID: id)
    }
}
