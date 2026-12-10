import AppKit
import Combine
import SwiftUI

/// Implements `PreviewPresenting`: window previews, Folder Pop and media controls next to a Dock
/// icon — from the system Dock (via `NativeDockObserver`) or from Hatch's own Dock.
///
/// Visibility rules:
/// * shown after a hover delay; switching icons while visible swaps content in place;
/// * when the icon hover ends, hidden after a grace period unless the pointer is in the panel or
///   on its way there (icon ↔ panel corridor); leaving the panel hides it the same way;
/// * hidden at once on Esc, a click outside, app activation, Space change or Mission Control.
@MainActor
final class PreviewController: PreviewPresenting, PreviewInteraction {
    let model = PreviewPanelModel()
    private var panel: HatchPanel?
    private let expanded = PreviewExpandedController()
    private let missionControl = PreviewMissionControlWatcher()

    // Placement
    private var anchor: CGRect = .zero
    private var edge: ScreenEdge = .bottom
    private var screen: NSScreen?
    /// Target window frame (outer, including the shadow inset).
    private var targetFrame: CGRect = .zero

    // Content
    private var currentApp: NSRunningApplication?
    private var windowsByID: [CGWindowID: WindowInfo] = [:]
    private var mediaSessions: [String: MediaSession] = [:]

    // State
    private(set) var isVisible = false
    private var anchorHovered = false
    private var started = false
    private var menuTracking = false
    private var hoverRegistered = false
    private var pendingShow: DispatchWorkItem?
    private var pendingHide: DispatchWorkItem?
    private var expandWork: DispatchWorkItem?
    private var nudgeWork: DispatchWorkItem?
    private var folderPresentWork: DispatchWorkItem?
    private var folderPresentToken: UUID?
    private var swipe = PreviewSwipeTracker()

    // Observation
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var tapHandler: UUID?
    private var notificationTokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var cancellables: Set<AnyCancellable> = []
    private var visibleCancellables: Set<AnyCancellable> = []
    private var mediaCancellable: AnyCancellable?
    private var folderCancellable: AnyCancellable?

    private var settings: PreviewSettings { PreviewStores.previews.value }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        model.interaction = self

        if !hoverRegistered {
            hoverRegistered = true
            NativeDockObserver.shared.onHover { [weak self] item in self?.dockHoverChanged(item) }
        }
        tapHandler = InputTap.shared.addHandler(priority: 50) { [weak self] type, event in
            self?.handleTap(type, event) ?? false
        }

        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.didActivateApplicationNotification) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != getpid() else { return }
            self?.hideImmediately()
        }
        observe(ws, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] _ in self?.hideImmediately() }
        observe(ws, NSWorkspace.didTerminateApplicationNotification) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier == self.currentApp?.processIdentifier, self.model.content == .windows else { return }
            self.hideImmediately()
        }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] _ in self?.hideImmediately() }
        observe(.default, NSMenu.didBeginTrackingNotification) { [weak self] _ in self?.menuTracking = true }
        observe(.default, NSMenu.didEndTrackingNotification) { [weak self] _ in
            self?.menuTracking = false
            DispatchQueue.main.async { self?.pointerMoved() }
        }

        missionControl.onActivate = { [weak self] in self?.hideImmediately() }
        missionControl.refresh()
        model.thumbnails.onUpdate = { [weak self] id, image in self?.expanded.offer(image, for: id) }

        // Store publishers fire before the value changes, so react on the next turn.
        Appearance.store.$value.map(\.theme).removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.rebuildRoot() } }
            .store(in: &cancellables)
        Appearance.store.$value.dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.relayout() } }
            .store(in: &cancellables)
        PreviewStores.previews.$value.dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.settingsChanged() } }
            .store(in: &cancellables)
        PreviewStores.media.$value.dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.mediaSettingsChanged() } }
            .store(in: &cancellables)
        PreviewStores.folderPop.$value.dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.model.folder?.settingsChanged() } }
            .store(in: &cancellables)
    }

    func stop() {
        guard started else { return }
        // A Folder Pop may be loading but not yet presented (hide() skips invisible panels).
        folderPresentWork?.cancel()
        folderPresentWork = nil
        folderPresentToken = nil
        model.folder?.deactivate()
        hide(animated: false)
        model.thumbnails.clear()
        started = false
        if let tapHandler { InputTap.shared.removeHandler(tapHandler) }
        tapHandler = nil
        for (center, token) in notificationTokens { center.removeObserver(token) }
        notificationTokens.removeAll()
        cancellables.removeAll()
        missionControl.stop()
        for session in mediaSessions.values { session.stop() }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { n in
            MainActor.assumeIsolated { handler(n) }
        }
        notificationTokens.append((center, token))
    }

    // MARK: - System Dock hover

    private func dockHoverChanged(_ item: NativeDockObserver.Item?) {
        guard started else { return }
        pendingShow?.cancel()
        pendingShow = nil
        guard let item else { requestHide(); return }
        let edge = NativeDockObserver.shared.edge
        let delay = isVisible ? 0.06 : settings.hoverDelay
        switch item.kind {
        case .app(_, let running):
            guard settings.enabled, let app = running, shouldPreview(app) else { requestHide(); return }
            schedule(after: delay) { [weak self] in self?.showWindows(for: app, anchor: item.frame, edge: edge) }
        case .folder(let url):
            guard PreviewStores.folderPop.value.enabled else { requestHide(); return }
            schedule(after: delay) { [weak self] in self?.showFolder(url, anchor: item.frame, edge: edge) }
        default:
            requestHide()
        }
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) {
        let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        pendingShow = work
        if delay <= 0.001 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func shouldPreview(_ app: NSRunningApplication) -> Bool {
        guard !app.isTerminated, app.processIdentifier != getpid() else { return false }
        if WindowFilters.isExcluded(app) { return false }
        if let id = app.bundleIdentifier, WindowFilters.store.value.noPreviewBundleIDs.contains(id) { return false }
        return true
    }

    // MARK: - PreviewPresenting

    var containsMouse: Bool {
        isVisible && visualFrame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    func showWindows(for app: NSRunningApplication, anchor: CGRect, edge: ScreenEdge) {
        pendingShow?.cancel()
        pendingShow = nil
        cancelHide()
        guard started, settings.enabled, shouldPreview(app) else {
            if isVisible { requestHide() }
            return
        }
        let switching = model.content != .windows || currentApp?.processIdentifier != app.processIdentifier
        anchorHovered = true
        setPlacement(anchor: anchor, edge: edge)
        if switching {
            expanded.hide()
            expandWork?.cancel()
            model.hoveredID = nil
            swipe.reset()
            detachFolder()
        }
        currentApp = app
        model.appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        model.appIcon = app.icon
        attachMedia(for: app)
        if model.content != .windows { model.content = .windows }
        reloadWindows()

        if model.entries.isEmpty && !settings.showEmptyState && mediaCardSize() == nil {
            if isVisible { hide(animated: true) }
            return
        }
        present()
    }

    func showFolder(_ url: URL, anchor: CGRect, edge: ScreenEdge) {
        pendingShow?.cancel()
        pendingShow = nil
        cancelHide()
        guard started, PreviewStores.folderPop.value.enabled else {
            if isVisible { requestHide() }
            return
        }
        anchorHovered = true
        setPlacement(anchor: anchor, edge: edge)
        expanded.hide()
        expandWork?.cancel()
        model.hoveredID = nil
        detachMedia()
        currentApp = nil
        windowsByID = [:]

        let root = url.standardizedFileURL
        let folder: FolderPopModel
        if let existing = model.folder, existing.rootURL == root {
            folder = existing
        } else {
            folder = FolderPopModel(root: root)
        }
        folder.availableSize = PreviewLayoutEngine.availableSize(anchor: anchor, edge: edge, screen: screen)
        folder.onDismiss = { [weak self] in self?.hideImmediately() }
        model.folder = folder
        let wasShowingFolder = isVisible && model.content == .folder
        model.content = .folder
        folderCancellable = folder.$panelSize.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.applyFrame(animated: true) } }

        folderPresentWork?.cancel()
        folderPresentWork = nil
        if wasShowingFolder || isVisible {
            folder.activate(completion: nil)
            present()
        } else {
            // Present once the listing is in (so the panel opens at its final size), or after a
            // short timeout for slow folders — whichever comes first.
            let token = UUID()
            folderPresentToken = token
            let presentOnce: () -> Void = { [weak self] in
                guard let self, self.started, self.folderPresentToken == token, self.model.folder === folder, self.anchorHovered else { return }
                self.folderPresentToken = nil
                self.folderPresentWork = nil
                self.present()
            }
            let work = DispatchWorkItem { MainActor.assumeIsolated { presentOnce() } }
            folderPresentWork = work
            folder.activate(completion: presentOnce)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        }
    }

    func requestHide() {
        pendingShow?.cancel()
        pendingShow = nil
        anchorHovered = false
        guard isVisible else {
            folderPresentWork?.cancel()
            folderPresentWork = nil
            return
        }
        scheduleHideCheck(after: settings.hideDelay)
    }

    func hideImmediately() {
        pendingShow?.cancel()
        pendingShow = nil
        folderPresentWork?.cancel()
        folderPresentWork = nil
        hide(animated: false)
    }

    // MARK: - Showing / hiding

    private func setPlacement(anchor: CGRect, edge: ScreenEdge) {
        self.anchor = anchor
        self.edge = edge
        screen = NSScreen.containing(cocoaPoint: anchor.center)
            ?? NSScreen.screens.max { $0.frame.intersection(anchor).area < $1.frame.intersection(anchor).area }
            ?? NSScreen.main
    }

    private func ensurePanel() -> HatchPanel {
        if let panel { return panel }
        let p = HatchPanel(level: .popUpMenu)
        p.acceptsMouseMovedEvents = true
        p.setRoot(PreviewRootView(model: model))
        panel = p
        return p
    }

    private func rebuildRoot() {
        panel?.setRoot(PreviewRootView(model: model))
    }

    private var visualSize: CGSize {
        switch model.content {
        case .windows: return model.layout.panelSize
        case .folder: return model.folder?.panelSize ?? CGSize(width: 360, height: 240)
        case .none: return CGSize(width: 240, height: 120)
        }
    }

    private func outerFrame(for size: CGSize) -> CGRect {
        let inset = PreviewMetrics.shadowInset
        let outer = CGSize(width: size.width + inset * 2, height: size.height + inset * 2)
        return PanelPlacement.frame(size: outer, anchor: anchor, edge: edge, gap: 0, screen: screen).integral
    }

    /// The visible (non-shadow) part of the panel, in Cocoa screen coordinates.
    private var visualFrame: CGRect {
        targetFrame.insetBy(dx: PreviewMetrics.shadowInset, dy: PreviewMetrics.shadowInset)
    }

    private func present() {
        let panel = ensurePanel()
        let frame = outerFrame(for: visualSize)
        targetFrame = frame
        let motion = Appearance.current
        if !isVisible {
            isVisible = true
            let fadingOut = panel.isVisible
            if !fadingOut { panel.alphaValue = 0 }
            panel.setFrame(frame, display: false)
            panel.present(frame: frame)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = motion.reduceMotion ? 0 : 0.14 / max(0.25, motion.animationSpeed)
                panel.animator().alphaValue = 1
            }
            installMonitors()
            startVisibleObservers()
            missionControl.refresh()
            if model.content == .windows {
                if settings.liveRefresh { model.thumbnails.startRefreshing(interval: settings.refreshInterval) }
                model.media?.start()
            }
            pointerMoved()
        } else {
            if panel.alphaValue < 1 { panel.animator().alphaValue = 1 }
            applyFrame(animated: true)
            if model.content == .windows {
                if settings.liveRefresh { model.thumbnails.startRefreshing(interval: settings.refreshInterval) }
                model.media?.start()
            }
        }
    }

    private func applyFrame(animated: Bool) {
        guard isVisible, let panel else { return }
        let frame = outerFrame(for: visualSize)
        targetFrame = frame
        guard frame != panel.frame else { return }
        let motion = Appearance.current
        if animated && !motion.reduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2 / max(0.25, motion.animationSpeed)
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func hide(animated: Bool) {
        cancelHide()
        expandWork?.cancel()
        expandWork = nil
        guard isVisible else { return }
        isVisible = false
        anchorHovered = false
        removeMonitors()
        visibleCancellables.removeAll()
        model.thumbnails.stopRefreshing()
        expanded.hide()
        model.hoveredID = nil
        model.nudge = nil
        model.media?.stop()
        model.folder?.deactivate()
        swipe.reset()
        guard let panel else { return }
        if animated && !Appearance.current.reduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12 / max(0.25, Appearance.current.animationSpeed)
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isVisible else { return }
                    panel.orderOut(nil)
                }
            })
        } else {
            panel.alphaValue = 0
            panel.orderOut(nil)
        }
    }

    // MARK: - Hide timing

    private func cancelHide() {
        pendingHide?.cancel()
        pendingHide = nil
    }

    private func scheduleHideCheck(after delay: TimeInterval) {
        guard pendingHide == nil else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hideCheck() } }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.02, delay), execute: work)
    }

    private func hideCheck() {
        pendingHide = nil
        guard isVisible, !anchorHovered else { return }
        // Stay while a menu is open, a drag is in progress or the pointer is in the panel or on
        // its way there; the mouse monitors re-arm the check when it leaves.
        if menuTracking || NSEvent.pressedMouseButtons != 0 || safeZoneContains(NSEvent.mouseLocation) { return }
        hide(animated: true)
    }

    /// Panel + icon + the corridor between them.
    private func safeZoneContains(_ p: CGPoint) -> Bool {
        let visual = visualFrame
        if visual.insetBy(dx: -6, dy: -6).contains(p) { return true }
        if anchor.insetBy(dx: -2, dy: -2).contains(p) { return true }
        let bridge: CGRect
        switch edge {
        case .bottom:
            bridge = CGRect(x: anchor.minX - 16, y: anchor.midY, width: anchor.width + 32, height: max(0, visual.minY - anchor.midY + 6))
        case .top:
            bridge = CGRect(x: anchor.minX - 16, y: visual.maxY - 6, width: anchor.width + 32, height: max(0, anchor.midY - visual.maxY + 6))
        case .left:
            bridge = CGRect(x: anchor.midX, y: anchor.minY - 16, width: max(0, visual.minX - anchor.midX + 6), height: anchor.height + 32)
        case .right:
            bridge = CGRect(x: visual.maxX - 6, y: anchor.minY - 16, width: max(0, anchor.midX - visual.maxX + 6), height: anchor.height + 32)
        }
        return bridge.contains(p)
    }

    // MARK: - Pointer tracking

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            let swallow = MainActor.assumeIsolated { self?.handleLocal(event) ?? false }
            return swallow ? nil : event
        }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    private func pointerMoved() {
        guard isVisible else { return }
        let p = NSEvent.mouseLocation
        updateHover(at: p)
        if anchorHovered { return }
        if safeZoneContains(p) {
            cancelHide()
        } else {
            scheduleHideCheck(after: min(settings.hideDelay, 0.2))
        }
    }

    private func localPoint(fromScreen p: CGPoint) -> CGPoint? {
        guard let panel else { return nil }
        let f = panel.frame
        return CGPoint(x: p.x - f.minX, y: f.maxY - p.y)
    }

    private func localPoint(_ event: NSEvent) -> CGPoint? {
        guard let panel, event.window === panel else { return nil }
        return CGPoint(x: event.locationInWindow.x, y: panel.frame.height - event.locationInWindow.y)
    }

    private func cardID(at local: CGPoint) -> CGWindowID? {
        if case .card(let id)? = model.region(at: local) { return id }
        return nil
    }

    private func updateHover(at p: CGPoint) {
        var id: CGWindowID?
        if model.content == .windows, let panel, panel.frame.contains(p),
           visualFrame.contains(p), let local = localPoint(fromScreen: p) {
            id = cardID(at: local)
        }
        guard id != model.hoveredID else { return }
        model.hoveredID = id
        hoverChanged(to: id)
    }

    private func hoverChanged(to id: CGWindowID?) {
        expandWork?.cancel()
        expandWork = nil
        if expanded.isVisible, expanded.windowID != id { expanded.hide() }
        guard let id, settings.expandOnHover, expanded.windowID != id else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.expand(id) }
        }
        expandWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.2, settings.expandDelay), execute: work)
    }

    private func expand(_ id: CGWindowID) {
        expandWork = nil
        guard isVisible, model.hoveredID == id, !menuTracking, NSEvent.pressedMouseButtons == 0,
              let w = windowsByID[id], let entry = model.entries.first(where: { $0.id == id }) else { return }
        expanded.show(entry: entry, windowFrame: w.frame, image: model.thumbnails.images[id] ?? Thumbnailer.shared.cached(id),
                      icon: model.appIcon, avoiding: visualFrame, edge: edge, screen: screen,
                      level: panel?.level ?? .popUpMenu)
    }

    // MARK: - Events

    private func handleTap(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard isVisible else { return false }
        switch type {
        case .keyDown:
            if event.keyCode == 53 {  // Esc
                hideImmediately()
                return true
            }
            return false
        case .mouseMoved, .leftMouseDragged:
            // Backstop for the NSEvent monitors: moves over our own non-activating panel are
            // not always delivered to either of them.
            pointerMoved()
            return false
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard !menuTracking else { return false }
            let p = Geometry.axToCocoa(event.location)
            if !visualFrame.insetBy(dx: -2, dy: -2).contains(p) {
                // A click anywhere else (including the Dock icon itself) dismisses previews.
                hideImmediately()
            }
            return false
        default:
            return false
        }
    }

    private func handleLocal(_ event: NSEvent) -> Bool {
        switch event.type {
        case .mouseMoved, .leftMouseDragged:
            pointerMoved()
            return false
        case .rightMouseDown:
            guard model.content == .windows, let local = localPoint(event) else { return false }
            switch model.region(at: local) {
            case .card(let id)?:
                showWindowMenu(id)
                return true
            case .header?:
                showAppMenu()
                return true
            default:
                return false
            }
        case .otherMouseDown:
            guard model.content == .windows, settings.middleClickCloses, event.buttonNumber == 2,
                  let local = localPoint(event), let id = cardID(at: local) else { return false }
            close(id)
            return true
        case .scrollWheel:
            guard let local = localPoint(event) else { return false }
            return handleScroll(event, at: local)
        default:
            return false
        }
    }

    private func handleScroll(_ event: NSEvent, at local: CGPoint) -> Bool {
        guard model.content == .windows else { return false }
        if model.region(at: local) == .media, let session = model.media, PreviewStores.media.value.scrollChangesVolume {
            session.scrollVolume(event)
            return true
        }
        guard settings.anySwipeEnabled, !model.layout.scrolls else { return false }
        switch swipe.handle(event, cardAt: { cardID(at: local) }) {
        case .ignore: return false
        case .consume: return true
        case .swipe(let id, let direction):
            performSwipe(id, direction)
            return true
        }
    }

    private func performSwipe(_ id: CGWindowID, _ direction: PreviewSwipeDirection) {
        guard let w = windowsByID[id] else { return }
        let wm = WindowManager.shared
        switch direction {
        case .down:
            guard settings.swipeToMinimize else { return }
            showNudge(id, direction)
            if !w.isMinimized { wm.setMinimized(w, true) }
        case .up:
            guard settings.swipeToFill else { return }
            hideImmediately()
            wm.tile(w, .maximize)
            wm.focus(w)
        case .left, .right:
            guard settings.swipeToTile else { return }
            hideImmediately()
            wm.tile(w, direction == .left ? .leftHalf : .rightHalf)
            wm.focus(w)
        }
    }

    private func showNudge(_ id: CGWindowID, _ direction: PreviewSwipeDirection) {
        nudgeWork?.cancel()
        model.nudge = PreviewNudge(id: id, direction: direction)
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.model.nudge = nil } }
        nudgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    // MARK: - Context menus

    private func showWindowMenu(_ id: CGWindowID) {
        guard let w = windowsByID[id] else { return }
        let menu = PreviewMenus.windowMenu(for: w) { [weak self] hideFirst, action in
            if hideFirst { self?.hideImmediately() }
            action()
        }
        popUp(menu)
    }

    private func showAppMenu() {
        guard let app = currentApp else { return }
        let menu = PreviewMenus.appMenu(for: app, hasWindows: !model.entries.isEmpty, panelScreen: screen) { [weak self] hideFirst, action in
            if hideFirst { self?.hideImmediately() }
            action()
        }
        popUp(menu)
    }

    private func popUp(_ menu: NSMenu) {
        expandWork?.cancel()
        expanded.hide()
        DispatchQueue.main.async { [weak self] in
            self?.menuTracking = true
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            self?.menuTracking = false
            self?.pointerMoved()
        }
    }

    // MARK: - Content

    private func reloadWindows() {
        guard model.content == .windows, let app = currentApp else { return }
        if app.isTerminated { hideImmediately(); return }
        var wins = WindowFilters.apply(WindowManager.shared.windows(for: app, includeMinimized: settings.includeMinimized))
        if !settings.includeHiddenApps && app.isHidden { wins = [] }
        windowsByID = Dictionary(wins.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let entries = wins.map(PreviewEntry.init)
        if entries != model.entries { model.entries = entries }
        model.thumbnails.load(entries)
        if let hovered = model.hoveredID, windowsByID[hovered] == nil {
            model.hoveredID = nil
            hoverChanged(to: nil)
        }
        relayout()
    }

    private func relayout() {
        guard model.content == .windows else { return }
        let media = PreviewStores.media.value
        let layout = PreviewLayoutEngine.compute(
            entries: model.entries, settings: settings, appearance: Appearance.current, edge: edge,
            available: PreviewLayoutEngine.availableSize(anchor: anchor, edge: edge, screen: screen),
            media: mediaCardSize(), mediaPlacement: media.placement)
        if layout != model.layout { model.layout = layout }
        applyFrame(animated: true)
    }

    private func startVisibleObservers() {
        visibleCancellables.removeAll()
        WindowManager.shared.$generation
            .dropFirst()
            .debounce(for: .milliseconds(40), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isVisible, self.model.content == .windows else { return }
                    self.reloadWindows()
                    if self.model.entries.isEmpty && !self.settings.showEmptyState && self.mediaCardSize() == nil {
                        self.hide(animated: true)
                    }
                }
            }
            .store(in: &visibleCancellables)
    }

    private func settingsChanged() {
        guard isVisible else { return }
        if model.content == .windows {
            reloadWindows()
            if settings.liveRefresh {
                model.thumbnails.startRefreshing(interval: settings.refreshInterval)
            } else {
                model.thumbnails.stopRefreshing()
            }
        }
    }

    // MARK: - Media

    private func attachMedia(for app: NSRunningApplication) {
        guard PreviewStores.media.value.enabled, let bid = app.bundleIdentifier,
              let kind = MediaPlayerKind(rawValue: bid) else {
            detachMedia()
            return
        }
        let session = mediaSessions[bid] ?? MediaSession(player: kind)
        mediaSessions[bid] = session
        if model.media !== session {
            model.media?.stop()
            model.media = session
        }
        if isVisible { session.start() }
        mediaCancellable = session.$nowPlaying.map { $0 != nil }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.relayout() } }
    }

    private func detachMedia() {
        mediaCancellable = nil
        model.media?.stop()
        if model.media != nil { model.media = nil }
    }

    private func mediaCardSize() -> CGSize? {
        let media = PreviewStores.media.value
        guard media.enabled, let session = model.media, session.nowPlaying != nil else { return nil }
        return CGSize(width: PreviewLayoutEngine.mediaWidth, height: PreviewLayoutEngine.mediaHeight(lyrics: media.lyricsEnabled))
    }

    private func mediaSettingsChanged() {
        guard isVisible, model.content == .windows, let app = currentApp else { return }
        attachMedia(for: app)
        model.media?.settingsChanged()
        relayout()
    }

    // MARK: - Folder

    private func detachFolder() {
        folderCancellable = nil
        folderPresentWork?.cancel()
        folderPresentWork = nil
        model.folder?.deactivate()
    }

    // MARK: - PreviewInteraction

    func focus(_ id: CGWindowID) {
        guard let w = windowsByID[id] else { return }
        hideImmediately()
        WindowManager.shared.focus(w)
    }

    func close(_ id: CGWindowID) {
        guard let w = windowsByID[id] else { return }
        if expanded.windowID == id { expanded.hide() }
        WindowManager.shared.close(w)
    }

    func toggleMinimize(_ id: CGWindowID) {
        guard let w = windowsByID[id] else { return }
        WindowManager.shared.toggleMinimized(w)
    }

    func zoom(_ id: CGWindowID) {
        guard let w = windowsByID[id] else { return }
        if settings.zoomAction == .fullScreen {
            hideImmediately()
            WindowManager.shared.toggleFullscreen(w)
        } else {
            WindowManager.shared.zoom(w)
        }
    }

    func shake(_ id: CGWindowID) {
        guard settings.shakeToFocus, let w = windowsByID[id] else { return }
        hideImmediately()
        WindowManager.shared.minimizeOthers(except: w)
        WindowManager.shared.focus(w)
    }

    func headerAction(_ action: PreviewHeaderAction) {
        guard let app = currentApp else { return }
        let wm = WindowManager.shared
        switch action {
        case .minimizeAll: wm.minimizeAll(of: app)
        case .restoreAll:
            hideImmediately()
            wm.restoreAll(of: app)
        case .closeAll: wm.closeAll(of: app)
        case .quit:
            hideImmediately()
            wm.quit(app)
        }
    }

    func openNewWindow() {
        guard let app = currentApp else { return }
        hideImmediately()
        if app.isHidden { app.unhide() }
        app.activate()
        let pid = app.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            let source = CGEventSource(stateID: .hidSystemState)
            let kVK_ANSI_N: CGKeyCode = 0x2D
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: kVK_ANSI_N, keyDown: down) else { continue }
                e.flags = .maskCommand
                e.postToPid(pid)
            }
        }
    }

    func activateApp() {
        guard let app = currentApp else { return }
        hideImmediately()
        WindowManager.shared.activate(app)
    }

    func pinMedia() {
        guard let session = model.media else { return }
        let near = visualFrame
        hideImmediately()
        MediaPinnedPlayer.shared.pin(session.player, near: near)
    }
}
