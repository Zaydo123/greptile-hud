import AppKit
import ApplicationServices

/// Watches the *system* Dock through Accessibility and reports which icon is hovered.
/// (Hatch's own replacement Dock reports hovers directly; see Dock module.)
@MainActor
final class NativeDockObserver {
    static let shared = NativeDockObserver()

    struct Item: Equatable {
        enum Kind: Equatable {
            case app(bundleURL: URL?, running: NSRunningApplication?)
            case folder(URL)
            case file(URL)
            case url(URL)
            case trash
            case minimizedWindow
            case other(String)
        }
        let kind: Kind
        let title: String
        /// Icon frame in Cocoa coordinates.
        let frame: CGRect
        let element: AXUIElement

        static func == (a: Item, b: Item) -> Bool { a.kind == b.kind && a.title == b.title && a.frame == b.frame }

        var runningApp: NSRunningApplication? {
            if case .app(_, let running) = kind { return running }
            return nil
        }
    }

    /// Called with the hovered item, or nil when the pointer leaves the Dock icons.
    private var hoverHandlers: [(Item?) -> Void] = []
    private(set) var hovered: Item?

    private var observer: AXNotificationObserver?
    private var dockList: AXUIElement?
    private var dockPID: pid_t = 0
    private var launchToken: NSObjectProtocol?
    private var retryTimer: Timer?

    private init() {}

    func onHover(_ handler: @escaping (Item?) -> Void) { hoverHandlers.append(handler) }

    /// Edge the system Dock is attached to (cached; refreshed every few seconds).
    private(set) var edge: ScreenEdge = .bottom
    private(set) var isAutohideEnabled = false

    private func refreshDockPrefs() {
        let prefs = UserDefaults(suiteName: "com.apple.dock")
        prefs?.synchronize()
        switch prefs?.string(forKey: "orientation") {
        case "left": edge = .left
        case "right": edge = .right
        default: edge = .bottom
        }
        isAutohideEnabled = prefs?.bool(forKey: "autohide") ?? false
    }

    func start() {
        refreshDockPrefs()
        attach()
        launchToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in
            guard (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == "com.apple.dock"
            else { return }
            MainActor.assumeIsolated {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard let self, self.launchToken != nil else { return }  // stopped meanwhile
                    self.attach()
                }
            }
        }
        // The Dock can restart without a launch notification reaching us (e.g. `killall Dock`).
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshDockPrefs()
                let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier ?? 0
                if pid != self.dockPID || self.dockList == nil { self.attach() }
            }
        }
    }

    /// Undoes `start()`.
    func stop() {
        if let launchToken { NSWorkspace.shared.notificationCenter.removeObserver(launchToken) }
        launchToken = nil
        retryTimer?.invalidate()
        retryTimer = nil
        observer?.invalidate()
        observer = nil
        dockList = nil
        dockPID = 0
    }

    /// The Dock application AX element (also hosts the Cmd-Tab switcher UI).
    var dockAppElement: AXUIElement? {
        guard dockPID != 0 else { return nil }
        return AXUIElement.application(dockPID)
    }

    /// All app icons currently in the Dock, with frames — used by gestures and dock locking.
    func items() -> [Item] {
        guard let list = dockList else { return [] }
        return list.children.compactMap(makeItem)
    }

    func item(atCocoaPoint p: CGPoint) -> Item? {
        items().first { $0.frame.insetBy(dx: -2, dy: -2).contains(p) }
    }

    private func attach() {
        observer?.invalidate()
        observer = nil
        dockList = nil
        guard Permissions.hasAccessibility,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return }
        dockPID = dock.processIdentifier
        let app = AXUIElement.application(dockPID)
        guard let list = app.children.first(where: { $0.role == kAXListRole as String }) else { return }
        dockList = list
        observer = AXNotificationObserver(pid: dockPID) { [weak self] _, notification in
            MainActor.assumeIsolated { self?.selectionChanged() }
        }
        observer?.add(kAXSelectedChildrenChangedNotification as String, to: list)
        Log.dock.info("Attached to system Dock (pid \(self.dockPID))")
    }

    private func selectionChanged() {
        let item = dockList?.elements(AXAttr.selectedChildren).first.flatMap(makeItem)
        guard item != hovered else { return }
        hovered = item
        for h in hoverHandlers { h(item) }
    }

    private func makeItem(_ el: AXUIElement) -> Item? {
        guard let axFrame = el.frame else { return nil }
        let title = el.title ?? ""
        let frame = Geometry.axToCocoa(axFrame)
        let kind: Item.Kind
        switch el.subrole ?? "" {
        case "AXApplicationDockItem":
            let url = el.url?.standardizedFileURL
            let running = url.flatMap { u in
                NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == u }
            } ?? NSWorkspace.shared.runningApplications.first { $0.localizedName == title && $0.activationPolicy == .regular }
            kind = .app(bundleURL: url, running: running)
        case "AXFolderDockItem":
            guard let u = el.url else { return nil }
            kind = .folder(u)
        case "AXDocumentDockItem", "AXFileDockItem":
            guard let u = el.url else { return nil }
            kind = .file(u)
        case "AXURLDockItem":
            guard let u = el.url else { return nil }
            kind = .url(u)
        case "AXTrashDockItem": kind = .trash
        case "AXMinimizedWindowDockItem": kind = .minimizedWindow
        case "AXSeparatorDockItem": return nil
        case let other: kind = .other(other)
        }
        return Item(kind: kind, title: title, frame: frame, element: el)
    }
}
