import AppKit
import Combine

/// Entry point for the Dock feature module. Called once from AppDelegate after launch.
@MainActor
enum DockModule {
    private static var controller: DockController?

    static func start() {
        guard controller == nil else { return }
        let c = DockController()
        controller = c
        Services.dock = c
        DockSettingsPanes.register()
        c.bootstrap()
    }

    /// Called from `applicationWillTerminate`: tears the dock down and gives the user their
    /// macOS Dock back if Hatch hid it.
    static func stop() {
        controller?.shutdown()
        DockNativeDockHider.restore()
        DockStores.settings.saveNow()
        DockStores.profiles.saveNow()
        controller = nil
        Services.dock = nil
    }
}

/// Runs the Hatch Dock: one `DockWindowController` per display, entry resolution, badges,
/// auto-hide inputs, pointer tracking and the native-Dock toggle.
@MainActor
final class DockController: DockPresenting {
    private(set) var windows: [String: DockWindowController] = [:]
    private var isRunning = false
    private var lastSettings = DockStores.settings.value
    private var cancellables: Set<AnyCancellable> = []
    private var runCancellables: Set<AnyCancellable> = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var screenToken: NSObjectProtocol?
    private var mouseMonitors: [Any] = []
    private var scrollMonitor: Any?
    private var pressTimer: Timer?
    private var pollTimer: Timer?
    private var badges: [String: String] = [:]
    private var rebuildScheduled = false
    private var overlapScheduled = false

    private var manager: DockProfileManager { DockProfileManager.shared }
    private var settings: DockSettings { DockStores.settings.value }

    // MARK: DockPresenting

    var isEnabled: Bool { settings.enabled }

    func setEnabled(_ enabled: Bool) { DockStores.settings.value.enabled = enabled }

    var profileNames: [String] {
        if manager.profiles.isEmpty { manager.ensureInitialProfile() }
        return manager.profiles.map(\.name)
    }

    var activeProfileName: String? { manager.activeProfile?.name }

    func activateProfile(named name: String) {
        guard let p = manager.profiles.first(where: { $0.name == name }) else { return }
        manager.activate(p.id)
    }

    // MARK: Lifecycle

    func bootstrap() {
        // Crash recovery: give the macOS Dock back if we left it hidden while the feature is off.
        let s = settings
        DockStores.settings.$value
            .sink { [weak self] new in
                DispatchQueue.main.async { self?.settingsChanged(new) }
            }
            .store(in: &cancellables)
        if s.enabled { startDock() }   // installs the per-display windows first…
        // …then hide (or restore). When hiding is wanted, always go through hide() even if a
        // previous run's record already says hidden: that rotates the owner token and arms this
        // session's crash watchdog (hide() keeps the saved values and skips the Dock restart).
        if wantsNativeDockHidden(settings) { DockNativeDockHider.hide() } else { reconcileNativeDock() }
    }

    func shutdown() {
        stopDock()
        cancellables.removeAll()
    }

    private func settingsChanged(_ new: DockSettings) {
        let old = lastSettings
        lastSettings = new
        if new.enabled != isRunning {
            if new.enabled { startDock() } else { stopDock() }
        }
        if new.enabled && !old.enabled && !new.hideNativeDock && !new.askedAboutNativeDock {
            // Weak: if Hatch is switched off before this fires, the controller is gone and
            // the alert never appears.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.offerToHideNativeDock() }
        }
        if isRunning, new != old {
            syncWindows()
            rebuildEntries()
        }
        reconcileNativeDock()  // after syncWindows, so it sees the windows that now exist
        guard isRunning else { return }
        if new.showBadges != old.showBadges { pollBadges() }
    }

    private func offerToHideNativeDock() {
        let store = DockStores.settings
        guard isRunning, store.value.enabled, !store.value.hideNativeDock, !store.value.askedAboutNativeDock else { return }
        store.value.askedAboutNativeDock = true
        let alert = NSAlert()
        alert.messageText = "Hide the macOS Dock?"
        alert.informativeText = "The Hatch Dock works best on its own. Hatch can hide the macOS Dock (it turns on auto-hide with a very long delay) and restores your exact settings when you turn this off or quit Hatch."
        alert.addButton(withTitle: "Hide macOS Dock")
        alert.addButton(withTitle: "Keep Both")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runAboveHUD() == .alertFirstButtonReturn { store.value.hideNativeDock = true }
    }

    private func startDock() {
        guard !isRunning else { return }
        isRunning = true
        manager.start()

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            workspaceTokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRebuild() }
            })
        }
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.willLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.appWillLaunch(app) }
        })
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleOverlapCheck() }
        })
        screenToken = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                             object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncWindows()
                self?.rebuildEntries()
                self?.reconcileNativeDock()
            }
        }

        manager.$activeProfileID.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.rebuildEntries() }
        }.store(in: &runCancellables)
        DockStores.profiles.$value.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.rebuildEntries() }
        }.store(in: &runCancellables)
        WindowFilters.store.$value.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.rebuildEntries() }
        }.store(in: &runCancellables)
        WindowManager.shared.$generation.sink { [weak self] _ in self?.scheduleOverlapCheck() }.store(in: &runCancellables)
        Appearance.store.$value.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.windows.values.forEach { $0.model.requestTick() } }
        }.store(in: &runCancellables)

        startPointerTracking()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollBadges() }
        }
        syncWindows()
        rebuildEntries()
        pollBadges()
        scheduleOverlapCheck()
        Log.dock.info("Hatch Dock started")
    }

    private func stopDock() {
        guard isRunning else { return }
        isRunning = false
        manager.stop()
        for t in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        workspaceTokens.removeAll()
        if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
        screenToken = nil
        runCancellables.removeAll()
        stopPointerTracking()
        pollTimer?.invalidate(); pollTimer = nil
        DockPopover.shared.close()
        for w in windows.values { w.close() }
        windows.removeAll()
        Log.dock.info("Hatch Dock stopped")
    }

    /// Hide the macOS Dock only while a Hatch Dock window is actually installed on at least
    /// one display; otherwise (e.g. every display switched off) the user would have no Dock.
    private func wantsNativeDockHidden(_ s: DockSettings) -> Bool {
        s.enabled && s.hideNativeDock && isRunning && !windows.isEmpty
    }

    private func reconcileNativeDock() {
        let want = wantsNativeDockHidden(settings)
        if want != DockNativeDockHider.isHiddenByHatch { DockNativeDockHider.sync(wantHidden: want) }
    }

    // MARK: Windows

    private func targetScreens(_ s: DockSettings? = nil) -> [NSScreen] {
        let s = s ?? settings
        switch s.displayMode {
        case .mainOnly:
            return NSScreen.screens.first.map { [$0] } ?? []
        case .allDisplays:
            return NSScreen.screens.filter { s.displays[$0.stableID]?.enabled ?? true }
        }
    }

    private func syncWindows() {
        guard isRunning else { return }
        let screens = targetScreens()
        let ids = Set(screens.map(\.stableID))
        for (id, w) in windows where !ids.contains(id) {
            w.close()
            windows[id] = nil
        }
        for screen in screens {
            let w = windows[screen.stableID] ?? DockWindowController(screen: screen, dock: self)
            windows[screen.stableID] = w
            w.update(screen: screen, settings: settings)
        }
    }

    func isInsideAnyDock(_ p: CGPoint) -> Bool {
        windows.values.contains { w in
            let local = w.viewPoint(fromScreen: p)
            return w.panel.isVisible && w.model.frame.background.insetBy(dx: -24, dy: -24).contains(local)
        }
    }

    // MARK: Entries

    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.rebuildScheduled = false
            self?.rebuildEntries()
        }
    }

    private func rebuildEntries() {
        guard isRunning else { return }
        let running = WindowManager.regularApps()
        let front = NSWorkspace.shared.frontmostApplication
        for w in windows.values {
            let profile = manager.profile(forDisplay: w.screenID)
            w.model.setEntries(buildEntries(profile: profile, running: running, front: front), profileID: profile?.id)
        }
    }

    private func buildEntries(profile: DockProfile?, running: [NSRunningApplication], front: NSRunningApplication?) -> [DockEntry] {
        let s = settings
        var out: [DockEntry] = []
        guard let profile else { return out }

        func badge(_ url: URL?) -> String? {
            guard s.showBadges, let url else { return nil }
            return badges[url.standardizedFileURL.path]
        }

        func make(_ item: DockItem, _ section: DockSection) -> DockEntry {
            var e = DockEntry(id: "item-\(item.id)", kind: .item(section), item: item, title: item.displayTitle)
            switch item.kind {
            case .app:
                if let ref = item.appRef {
                    let app = ref.runningApp(in: running)
                    e.app = app
                    e.appURL = ref.url ?? app?.bundleURL
                    if let name = app?.localizedName { e.title = name }
                    e.isFrontmost = app != nil && app?.processIdentifier == front?.processIdentifier
                    e.isHidden = app?.isHidden ?? false
                    e.badge = badge(e.appURL)
                }
            case .group:
                let members = (item.apps ?? []).compactMap { $0.runningApp(in: running) }
                e.groupRunning = !members.isEmpty
                e.isFrontmost = members.contains { $0.processIdentifier == front?.processIdentifier }
                if item.title?.isEmpty ?? true {
                    e.title = (item.apps ?? []).prefix(3).map(\.name).joined(separator: ", ")
                    if e.title.isEmpty { e.title = "App Group" }
                }
            default:
                break
            }
            return e
        }

        if !profile.leadingWidgets.isEmpty {
            out.append(DockEntry(id: "widgets-l-\(profile.id)", kind: .widgets(leading: true), title: "", widgets: profile.leadingWidgets))
        }
        out += profile.items.map { make($0, .items) }

        if s.showRunningApps {
            var representedPaths = Set<String>(), representedIDs = Set<String>()
            for item in profile.allItems {
                for ref in item.representedApps {
                    representedPaths.insert(ref.path)
                    if let id = ref.bundleID { representedIDs.insert(id) }
                }
            }
            for app in running where !WindowFilters.isExcluded(app) {
                if let id = app.bundleIdentifier, representedIDs.contains(id) { continue }
                if let path = app.bundleURL?.standardizedFileURL.path, representedPaths.contains(path) { continue }
                let key = app.bundleIdentifier ?? "pid\(app.processIdentifier)"
                out.append(DockEntry(id: "run-\(key)", kind: .running, app: app, appURL: app.bundleURL,
                                     title: app.localizedName ?? key,
                                     isFrontmost: app.processIdentifier == front?.processIdentifier,
                                     isHidden: app.isHidden, badge: badge(app.bundleURL)))
            }
        }

        if !profile.others.isEmpty {
            out.append(DockEntry(id: "section-separator", kind: .sectionSeparator, title: ""))
            out += profile.others.map { make($0, .others) }
        }
        if !profile.trailingWidgets.isEmpty {
            out.append(DockEntry(id: "widgets-t-\(profile.id)", kind: .widgets(leading: false), title: "", widgets: profile.trailingWidgets))
        }
        if s.showProfileButton {
            out.append(DockEntry(id: "profile-button", kind: .profileButton, title: profile.name))
        }
        return out
    }

    private func appWillLaunch(_ app: NSRunningApplication) {
        guard let path = app.bundleURL?.standardizedFileURL.path else { return }
        for w in windows.values {
            for e in w.model.entries where e.appURL?.standardizedFileURL.path == path {
                w.model.startBounce(entryID: e.id, app: app)
            }
        }
    }

    // MARK: Badges & Trash state

    private func pollBadges() {
        guard isRunning else { return }
        var map: [String: String] = [:]
        if settings.showBadges {
            for item in NativeDockObserver.shared.items() {
                guard case .app(let url, let running) = item.kind,
                      let key = (url ?? running?.bundleURL)?.standardizedFileURL.path,
                      let label = item.element.string("AXStatusLabel"), !label.isEmpty else { continue }
                map[key] = label
            }
        }
        let trashFull = DockFileActions.trashHasItems()
        let trashChanged = trashFull != DockIcons.trashIsFull
        DockIcons.trashIsFull = trashFull
        if map != badges {
            badges = map
            for w in windows.values { w.model.updateBadges(map) }
        }
        if trashChanged { for w in windows.values { w.model.objectWillChange.send() } }
    }

    // MARK: Auto-hide inputs

    private func scheduleOverlapCheck() {
        guard isRunning, !overlapScheduled else { return }
        let s = settings
        guard s.autoHide == .whenOverlapped || s.hideInFullScreen else { return }
        overlapScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.overlapScheduled = false
            self?.checkOverlap()
        }
    }

    private func checkOverlap() {
        guard isRunning else { return }
        let windowsOnSpace = WindowManager.shared.allWindows(scope: .currentSpace, includeMinimized: false, includeHiddenApps: false)
            .filter { $0.isOnScreen && !$0.isMinimized }
        for w in windows.values {
            let reserved = w.reservedScreenRect
            let overlapped = windowsOnSpace.contains { $0.cocoaFrame.intersects(reserved) }
            let full = windowsOnSpace.contains { $0.isFullscreen && $0.screen?.displayID == w.screen.displayID }
            if overlapped != w.overlapped || full != w.fullScreenActive {
                w.overlapped = overlapped
                w.fullScreenActive = full
                w.applyAutoHide(animated: true)
            }
        }
    }

    // MARK: Pointer tracking

    private func startPointerTracking() {
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                            .leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.pointerEvent(e) }
        }) { mouseMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.pointerEvent(e) }
            return e
        }) { mouseMonitors.append(m) }
        // Scroll over a widget stack pages it.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            let swallow = MainActor.assumeIsolated { self?.handleScroll(e) ?? false }
            return swallow ? nil : e
        }
    }

    private func stopPointerTracking() {
        for m in mouseMonitors { NSEvent.removeMonitor(m) }
        mouseMonitors.removeAll()
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        pressTimer?.invalidate(); pressTimer = nil
    }

    private func pointerEvent(_ e: NSEvent) {
        let p = NSEvent.mouseLocation
        for w in windows.values { w.pointerMoved(p) }
        // While a button is held (e.g. dragging files from Finder) other apps get the events,
        // so poll the pointer to keep click-through regions and drop targets up to date.
        if (e.type == .leftMouseDown || e.type == .leftMouseDragged || e.type == .rightMouseDown), pressTimer == nil {
            pressTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self else { t.invalidate(); return }
                    let loc = NSEvent.mouseLocation
                    for w in self.windows.values { w.pointerMoved(loc) }
                    if NSEvent.pressedMouseButtons == 0 {
                        t.invalidate()
                        self.pressTimer = nil
                    }
                }
            }
        }
    }

    private var scrollAccumulator: CGFloat = 0
    private var lastScrollPage = Date.distantPast

    private func handleScroll(_ e: NSEvent) -> Bool {
        guard let window = e.window, window.identifier == .hatchDockPanel,
              let w = windows.values.first(where: { $0.panel === window }) else { return false }
        let p = w.container.convert(e.locationInWindow, from: nil)
        guard let i = w.model.entryIndex(at: p), w.model.entries[i].isWidgets, w.model.entries[i].widgets.count > 1 else { return false }
        let delta = abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX) ? e.scrollingDeltaY : -e.scrollingDeltaX
        scrollAccumulator += e.hasPreciseScrollingDeltas ? delta : delta * 10
        if abs(scrollAccumulator) > 24, Date().timeIntervalSince(lastScrollPage) > 0.35 {
            w.model.pageWidgets(w.model.entries[i].id, by: scrollAccumulator > 0 ? -1 : 1)
            scrollAccumulator = 0
            lastScrollPage = Date()
        }
        if e.phase == .ended || e.momentumPhase == .ended { scrollAccumulator = 0 }
        return true
    }
}

extension DockWindowController {
    /// The strip of screen the dock occupies when shown (for "hide when a window overlaps").
    var reservedScreenRect: CGRect {
        let m = model
        let length = m.isVertical ? m.frame.background.height : m.frame.background.width
        let start = m.isVertical ? m.frame.background.minY : m.frame.background.minX
        let r = m.rect(main: start, length: length, cross: 0, thickness: m.inset + m.thickness)
        return screenRect(r)
    }
}
