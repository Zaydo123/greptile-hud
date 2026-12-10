import AppKit
import ApplicationServices
import Combine

/// A top-level window belonging to a regular app.
struct WindowInfo: Identifiable, Hashable {
    let id: CGWindowID
    let pid: pid_t
    let element: AXUIElement
    var title: String
    /// Accessibility coordinates (top-left origin).
    var frame: CGRect
    var isMinimized: Bool
    var isFullscreen: Bool
    /// False when the window lives on another Space (or is minimized / its app hidden).
    var isOnScreen: Bool
    let app: NSRunningApplication

    var appName: String { app.localizedName ?? app.bundleIdentifier ?? "App" }
    var bundleID: String? { app.bundleIdentifier }
    var isAppHidden: Bool { app.isHidden }
    /// Title for display; falls back to the app name for untitled windows.
    var displayTitle: String { title.isEmpty ? appName : title }
    var cocoaFrame: CGRect { Geometry.axToCocoa(frame) }
    var screen: NSScreen? { NSScreen.containing(axRect: frame) }

    static func == (a: WindowInfo, b: WindowInfo) -> Bool {
        a.id == b.id && a.title == b.title && a.isMinimized == b.isMinimized && a.frame == b.frame
            && a.isOnScreen == b.isOnScreen && a.isFullscreen == b.isFullscreen
    }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum WindowScope: String, Codable, CaseIterable, Identifiable {
    case all, currentSpace, currentDisplay, currentApp
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .all: return "All windows"
        case .currentSpace: return "Current Space"
        case .currentDisplay: return "Current display"
        case .currentApp: return "Current app"
        }
    }
}

/// Discovers windows and performs actions on them. All public API is main-thread.
///
/// Discovery combines Accessibility (`kAXWindowsAttribute`, current Space) with a background
/// "remote token" sweep that finds windows on other Spaces. Results are cached per app and
/// refreshed on AX notifications, so `windows(for:)` is fast enough to call on hover.
@MainActor
final class WindowManager: ObservableObject {
    static let shared = WindowManager()

    /// Incremented whenever windows appear/disappear/change; observe to refresh UI.
    @Published private(set) var generation = 0
    /// Most-recently-focused ordering of window IDs.
    private(set) var mru = MRUList<CGWindowID>()
    /// Windows that the user minimized most recently, per app (for "restore" gestures).
    private(set) var lastMinimized: [pid_t: [CGWindowID]] = [:]

    private var appObservers: [pid_t: AXNotificationObserver] = [:]
    private var offSpaceCache: [pid_t: [AXUIElement]] = [:]
    private var sweepInFlight: Set<pid_t> = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private let sweepQueue = DispatchQueue(label: "hatch.window-sweep", qos: .utility, attributes: .concurrent)
    var includeOtherSpaces = true

    private init() {}

    private(set) var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let nc = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                self?.recordFocus(of: app)
                self?.bump()
            }
        })
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                // Give the app a moment to create its AX hierarchy.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    guard let self, self.isRunning, !app.isTerminated else { return }
                    self.observe(app)
                    self.bump()
                }
            }
        })
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                self?.appObservers[app.processIdentifier]?.invalidate()
                self?.appObservers[app.processIdentifier] = nil
                self?.offSpaceCache[app.processIdentifier] = nil
                self?.lastMinimized[app.processIdentifier] = nil
                self?.bump()
            }
        })
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            workspaceTokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.bump() }
            })
        }
        for app in Self.regularApps() { observe(app) }
        // Seed MRU with current z-order so the switcher is sensible on first use.
        for id in Self.onScreenWindowIDs().reversed() { mru.touch(id) }
        if let front = NSWorkspace.shared.frontmostApplication { recordFocus(of: front) }
    }

    /// Undoes `start()` (used when the Hatch feature is switched off inside GreptileHUD).
    func stop() {
        isRunning = false
        for t in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        workspaceTokens.removeAll()
        for o in appObservers.values { o.invalidate() }
        appObservers.removeAll()
        offSpaceCache.removeAll()
        lastMinimized.removeAll()
    }

    // MARK: Queries

    static func regularApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != getpid()
        }
    }

    /// What the window server knows about each window: its level and whether it's on screen.
    struct CGSnapshot {
        var layer: [CGWindowID: Int] = [:]
        var onScreen: Set<CGWindowID> = []

        static func take() -> CGSnapshot {
            var snap = CGSnapshot()
            guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
            else { return snap }
            for info in list {
                guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
                snap.layer[id] = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
                if (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true { snap.onScreen.insert(id) }
            }
            return snap
        }
    }

    /// Window IDs currently visible on any display, front-to-back.
    static func onScreenWindowIDs() -> [CGWindowID] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0 else { return nil }
            return (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
    }

    /// Windows of one app, most-recently-used first.
    func windows(for app: NSRunningApplication, includeMinimized: Bool = true, includeOtherSpaces: Bool? = nil) -> [WindowInfo] {
        let snapshot = CGSnapshot.take()
        var result = collect(app: app, snapshot: snapshot, includeOtherSpaces: includeOtherSpaces ?? self.includeOtherSpaces)
        if !includeMinimized { result.removeAll { $0.isMinimized } }
        return mru.sorted(result, key: \.id)
    }

    /// Windows across apps, most-recently-used first.
    func allWindows(scope: WindowScope = .all, includeMinimized: Bool = true, includeHiddenApps: Bool = true) -> [WindowInfo] {
        let snapshot = CGSnapshot.take()
        var apps = Self.regularApps()
        if scope == .currentApp, let front = NSWorkspace.shared.frontmostApplication {
            apps = apps.filter { $0.processIdentifier == front.processIdentifier }
        }
        if !includeHiddenApps { apps.removeAll(where: \.isHidden) }
        var all: [WindowInfo] = []
        for app in apps {
            all += collect(app: app, snapshot: snapshot, includeOtherSpaces: includeOtherSpaces && scope != .currentSpace)
        }
        if !includeMinimized { all.removeAll { $0.isMinimized } }
        switch scope {
        case .currentSpace:
            all.removeAll { !$0.isOnScreen && !$0.isMinimized && !$0.isAppHidden }
        case .currentDisplay:
            let screen = NSScreen.underMouse
            all.removeAll { !($0.screen?.isSameDisplay(as: screen) ?? false) }
        default: break
        }
        return mru.sorted(all, key: \.id)
    }

    func window(id: CGWindowID) -> WindowInfo? {
        allWindows().first { $0.id == id }
    }

    private func collect(app: NSRunningApplication, snapshot: CGSnapshot, includeOtherSpaces: Bool) -> [WindowInfo] {
        let appEl = AXUIElement.application(app.processIdentifier)
        appEl.setMessagingTimeout(0.25)
        var elements = appEl.elements(AXAttr.windows)
        if includeOtherSpaces {
            elements += offSpaceCache[app.processIdentifier] ?? []
            scheduleSweep(app.processIdentifier)
        }
        var seen = Set<CGWindowID>()
        var out: [WindowInfo] = []
        for el in elements {
            guard let id = el.windowID, !seen.contains(id) else { continue }
            guard let info = makeInfo(el, id: id, app: app, snapshot: snapshot) else { continue }
            seen.insert(id)
            out.append(info)
        }
        return out
    }

    /// Decides whether an AX window is a real, user-facing window. Rejects the overlays,
    /// HUDs, status pills and never-shown windows that many apps (often Electron apps such as
    /// dictation tools) keep around, which would otherwise pollute previews and the switcher.
    private func makeInfo(_ el: AXUIElement, id: CGWindowID, app: NSRunningApplication, snapshot: CGSnapshot) -> WindowInfo? {
        guard el.role == kAXWindowRole as String else { return nil }
        let subrole = el.subrole ?? ""
        let isDialog = subrole == kAXDialogSubrole as String
        guard subrole == kAXStandardWindowSubrole as String || isDialog else { return nil }
        guard let frame = el.frame, frame.width >= 40, frame.height >= 40 else { return nil }
        // Only normal-level windows: floating panels, overlays and status items sit higher.
        guard let layer = snapshot.layer[id], layer == 0 else { return nil }
        // Dialogs without a close button are HUDs/overlays, not windows you switch to.
        if isDialog && el.element(AXAttr.closeButton) == nil { return nil }
        let minimized = el.bool(AXAttr.minimized) ?? false
        let onScreen = snapshot.onScreen.contains(id)
        // Off screen, not minimized, app not hidden: either on another Space (keep) or created
        // but never shown / ordered out (drop). Ordered-out windows belong to no Space.
        if !onScreen && !minimized && !app.isHidden, PrivateAPIs.isOnNoSpace(windowID: id) {
            return nil
        }
        return WindowInfo(id: id, pid: app.processIdentifier, element: el,
                          title: el.title ?? "",
                          frame: frame, isMinimized: minimized,
                          isFullscreen: el.bool(AXAttr.fullScreen) ?? false,
                          isOnScreen: onScreen, app: app)
    }

    /// Finds windows on other Spaces by probing remote AX tokens. Runs off the main thread with
    /// a time budget; results feed the next query.
    private func scheduleSweep(_ pid: pid_t) {
        guard !sweepInFlight.contains(pid) else { return }
        sweepInFlight.insert(pid)
        sweepQueue.async { [weak self] in
            let found = Self.bruteForceWindows(pid: pid)
            DispatchQueue.main.async {
                guard let self else { return }
                self.sweepInFlight.remove(pid)
                guard self.isRunning else { return }  // stopped while sweeping: drop the results
                let oldIDs = Set((self.offSpaceCache[pid] ?? []).compactMap(\.windowID))
                self.offSpaceCache[pid] = found
                if Set(found.compactMap(\.windowID)) != oldIDs { self.bump() }
            }
        }
    }

    nonisolated private static func bruteForceWindows(pid: pid_t) -> [AXUIElement] {
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(4..<8, with: withUnsafeBytes(of: Int32(0)) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f_636f)) { Data($0) })
        var out: [AXUIElement] = []
        let deadline = Date().addingTimeInterval(0.1)
        for elementID: UInt64 in 0..<1000 {
            if Date() > deadline { break }
            token.replaceSubrange(12..<20, with: withUnsafeBytes(of: elementID) { Data($0) })
            guard let el = _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue() else { continue }
            let sub = el.subrole
            if sub == kAXStandardWindowSubrole as String || sub == kAXDialogSubrole as String {
                out.append(el)
            }
        }
        return out
    }

    // MARK: Observation

    private func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard appObservers[pid] == nil, app.activationPolicy == .regular else { return }
        guard let obs = AXNotificationObserver(pid: pid, handler: { [weak self] element, notification in
            MainActor.assumeIsolated { self?.handle(notification, element: element, pid: pid) }
        }) else { return }
        let appEl = AXUIElement.application(pid)
        for n in [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
                  kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                  kAXTitleChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification] {
            obs.add(n as String, to: appEl)
        }
        appObservers[pid] = obs
    }

    private func handle(_ notification: String, element: AXUIElement, pid: pid_t) {
        switch notification {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            if let id = element.windowID { mru.touch(id) }
        case kAXWindowMiniaturizedNotification:
            if let id = element.windowID { lastMinimized[pid, default: []].append(id) }
        case kAXWindowDeminiaturizedNotification:
            if let id = element.windowID { lastMinimized[pid]?.removeAll { $0 == id } }
        default: break
        }
        bump()
    }

    private func recordFocus(of app: NSRunningApplication) {
        let appEl = AXUIElement.application(app.processIdentifier)
        if let w = appEl.element(AXAttr.focusedWindow), let id = w.windowID { mru.touch(id) }
    }

    private var bumpScheduled = false
    private func bump() {
        guard !bumpScheduled else { return }
        bumpScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.bumpScheduled = false
            self?.generation &+= 1
        }
    }

    // MARK: Actions

    /// Brings the window (and its app) to the front, un-minimizing / un-hiding as needed.
    func focus(_ w: WindowInfo) {
        if w.app.isHidden { w.app.unhide() }
        if w.isMinimized { w.element.set(AXAttr.minimized, bool: false) }
        if !PrivateAPIs.focusWindow(pid: w.pid, windowID: w.id) {
            w.app.activate()
        }
        w.element.perform(kAXRaiseAction as String)
        w.element.set(AXAttr.main, bool: true)
        AXUIElement.application(w.pid).set(AXAttr.focusedWindow, w.element)
        mru.touch(w.id)
        bump()
    }

    func activate(_ app: NSRunningApplication) {
        if app.isHidden { app.unhide() }
        if let w = windows(for: app).first(where: { !$0.isMinimized }) ?? windows(for: app).first {
            focus(w)
        } else {
            app.activate()
            // No windows: ask the app to open one, like clicking its Dock icon does.
            if let url = app.bundleURL {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    func close(_ w: WindowInfo) {
        if let button = w.element.element(AXAttr.closeButton) {
            button.perform(kAXPressAction as String)
        }
        mru.remove(w.id)
        bump()
    }

    func setMinimized(_ w: WindowInfo, _ minimized: Bool) {
        w.element.set(AXAttr.minimized, bool: minimized)
        bump()
    }

    func toggleMinimized(_ w: WindowInfo) { setMinimized(w, !w.isMinimized) }

    func toggleFullscreen(_ w: WindowInfo) {
        if !w.isOnScreen || w.isMinimized { focus(w) }
        w.element.set(AXAttr.fullScreen, bool: !w.isFullscreen)
        bump()
    }

    /// Zoom button behaviour (fill screen without entering a full-screen Space).
    func zoom(_ w: WindowInfo) {
        if let zoom = w.element.element(AXAttr.fullScreenButton) {
            zoom.perform("AXZoomWindow")
        } else {
            tile(w, .maximize)
        }
    }

    func tile(_ w: WindowInfo, _ position: TilePosition, on screen: NSScreen? = nil, gap: CGFloat = 0) {
        if w.isMinimized { w.element.set(AXAttr.minimized, bool: false) }
        if w.isFullscreen { w.element.set(AXAttr.fullScreen, bool: false) }
        guard let target = screen ?? w.screen ?? NSScreen.main else { return }
        let rect = position.rect(in: target.axVisibleFrame, current: w.frame, gap: gap)
        setFrame(w.element, rect)
        bump()
    }

    /// Moves a window to another display keeping its relative position and size.
    func move(_ w: WindowInfo, to screen: NSScreen) {
        guard let from = w.screen, !from.isSameDisplay(as: screen) else { return }
        let src = from.axVisibleFrame, dst = screen.axVisibleFrame
        let sx = dst.width / src.width, sy = dst.height / src.height
        let rect = CGRect(x: dst.minX + (w.frame.minX - src.minX) * sx,
                          y: dst.minY + (w.frame.minY - src.minY) * sy,
                          width: min(w.frame.width, dst.width), height: min(w.frame.height, dst.height))
        setFrame(w.element, rect)
        bump()
    }

    func setFrame(_ el: AXUIElement, _ rect: CGRect) {
        // position → size → position handles apps that clamp size to the current screen.
        el.setPosition(rect.origin)
        el.setSize(rect.size)
        el.setPosition(rect.origin)
    }

    func hide(_ app: NSRunningApplication) { app.hide() }

    func quit(_ app: NSRunningApplication, force: Bool = false) {
        if force { app.forceTerminate() } else { app.terminate() }
    }

    /// Relaunches an app (useful for unresponsive apps).
    func relaunch(_ app: NSRunningApplication) {
        guard let url = app.bundleURL else { return }
        app.forceTerminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func minimizeAll(of app: NSRunningApplication) {
        for w in windows(for: app) where !w.isMinimized { w.element.set(AXAttr.minimized, bool: true) }
        bump()
    }

    func restoreAll(of app: NSRunningApplication) {
        if app.isHidden { app.unhide() }
        for w in windows(for: app) where w.isMinimized { w.element.set(AXAttr.minimized, bool: false) }
        app.activate()
        bump()
    }

    func closeAll(of app: NSRunningApplication) {
        for w in windows(for: app) { close(w) }
    }

    /// Moves every window of the app onto `screen` (defaults to the display under the pointer).
    func gather(_ app: NSRunningApplication, to screen: NSScreen? = nil) {
        guard let target = screen ?? NSScreen.underMouse else { return }
        for w in windows(for: app) where !w.isMinimized { move(w, to: target) }
    }

    /// Minimizes every other window on the same display ("shake to focus").
    func minimizeOthers(except keep: WindowInfo) {
        let screen = keep.screen
        for w in allWindows(scope: .all, includeMinimized: false) where w.id != keep.id && (w.screen?.isSameDisplay(as: screen) ?? false) && w.isOnScreen {
            w.element.set(AXAttr.minimized, bool: true)
        }
        bump()
    }

    /// Restores the window this app minimized most recently. Returns false if none.
    @discardableResult
    func restoreLastMinimized(of app: NSRunningApplication) -> Bool {
        let wins = windows(for: app)
        while let id = lastMinimized[app.processIdentifier]?.popLast() {
            if let w = wins.first(where: { $0.id == id && $0.isMinimized }) {
                focus(w)
                return true
            }
        }
        if let w = wins.first(where: \.isMinimized) { focus(w); return true }
        return false
    }

    func minimizeFrontWindow(of app: NSRunningApplication) {
        if let w = windows(for: app, includeMinimized: false).first { setMinimized(w, true) }
    }
}
