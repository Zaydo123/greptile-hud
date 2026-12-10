import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine

/// Adds a row of window previews above the native ⌘⇥ app switcher.
///
/// The native switcher is never intercepted: ⌘⇥ passes straight through, and we only *watch*
/// the Dock's Accessibility tree (the switcher is an `AXList` with subrole
/// `AXProcessSwitcherList` inside the Dock process) to learn which app is selected. ⌘↓ / ⌘`
/// move through that app's windows; if the user picked one, it is focused right after the
/// native switch completes on ⌘ release. Otherwise native behaviour is untouched.
@MainActor
final class CmdTabEnhancer {
    private let model = SwitcherModel()
    private let panel = HatchPanel(level: .popUpMenu)
    private lazy var thumbnails = SwitcherThumbnailLoader(model: model)
    private var tapID: UUID?
    private var timer: Timer?
    private var active = false
    private var switcherList: AXUIElement?
    private var currentPID: pid_t?
    private var currentTitle: String?
    /// True once the user moved through windows or clicked one; only then do we override.
    private var picked = false
    /// After a click, stay out of the way until ⌘ is released.
    private var suppressed = false
    private var swallowedKeyUps: Set<UInt16> = []
    private var rootTheme: AppearanceSettings.Theme?
    private var lastFrame: CGRect = .zero

    private var settings: CmdTabSettings { SwitcherStores.cmdTab.value }

    init() {
        model.onSelect = { [weak self] i in self?.clicked(i) }
        model.onHover = nil
        model.onButton = { [weak self] i, button in self?.cardButton(i, button) }
    }

    func start() {
        guard tapID == nil else { return }
        tapID = InputTap.shared.addHandler(priority: 50) { [weak self] type, event in
            self?.handle(type, event) ?? false
        }
    }

    func stop() {
        if let tapID { InputTap.shared.removeHandler(tapID) }
        tapID = nil
        deactivate()
    }

    // MARK: Event tap

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .keyDown: return keyDown(event)
        case .keyUp: return swallowedKeyUps.remove(event.keyCode) != nil
        case .flagsChanged:
            if active && !event.modifierFlags.contains(.command) { finish() }
            return false
        default: return false
        }
    }

    private func keyDown(_ event: CGEvent) -> Bool {
        let code = event.keyCode
        let flags = event.modifierFlags.shortcutRelevant
        if !active {
            guard settings.enabled, code == UInt16(kVK_Tab), flags.contains(.command),
                  flags.isDisjoint(with: [.option, .control]) else { return false }
            activate()
            return false   // never swallow ⌘⇥: the native switcher must open
        }
        switch Int(code) {
        case kVK_Escape:
            deactivate()   // native switcher cancels too
            return false
        case kVK_Tab:
            return false
        default:
            break
        }
        guard panel.isVisible, !model.items.isEmpty, !suppressed else { return false }
        let st = settings
        let combos = [st.nextWindow.combo, st.nextWindowAlternate.combo].compactMap { $0 }
        for combo in combos where combo.keyCode == code {
            let mods = combo.modifierFlags
            if flags == mods {
                step(1); swallowedKeyUps.insert(code); return true
            }
            if !mods.contains(.shift) && flags == mods.union(.shift) {
                step(-1); swallowedKeyUps.insert(code); return true
            }
        }
        if code == UInt16(kVK_UpArrow) && flags == .command {
            step(-1); swallowedKeyUps.insert(code); return true
        }
        return false
    }

    // MARK: Session

    private func activate() {
        active = true
        picked = false
        suppressed = false
        currentPID = nil
        currentTitle = nil
        switcherList = nil
        model.items = []
        timer?.invalidate()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // The native switcher appears a moment after ⌘⇥; poll soon rather than waiting a full tick.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.poll() }
    }

    private func deactivate() {
        active = false
        timer?.invalidate()
        timer = nil
        switcherList = nil
        thumbnails.cancel()
        hidePanel()
    }

    /// ⌘ released: the native switcher activates its app; then focus the window the user picked.
    private func finish() {
        let target = picked ? model.selectedItem?.window : nil
        deactivate()
        guard let target else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            WindowManager.shared.focus(target)
        }
        // Some apps re-raise their own main window after activation; check once more.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            let appEl = AXUIElement.application(target.pid)
            appEl.setMessagingTimeout(0.2)
            if appEl.element(AXAttr.focusedWindow)?.windowID != target.id {
                WindowManager.shared.focus(target)
            }
        }
    }

    private func poll() {
        guard active else { return }
        if !SwitcherKeyboard.currentFlags.contains(.command) { finish(); return }
        guard !suppressed else { return }
        guard let list = processSwitcherList(), let listFrame = list.frame else { hidePanel(); return }
        guard let selected = selectedChild(of: list), let app = runningApp(for: selected) else { hidePanel(); return }
        if app.processIdentifier != currentPID {
            currentPID = app.processIdentifier
            load(app)
        }
        guard !model.items.isEmpty else { hidePanel(); return }
        showPanel(above: Geometry.axToCocoa(listFrame))
    }

    // MARK: Native switcher (Dock AX tree)

    private func processSwitcherList() -> AXUIElement? {
        if let cached = switcherList, cached.role != nil { return cached }
        switcherList = nil
        let dock = NativeDockObserver.shared.dockAppElement
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
                .map { AXUIElement.application($0.processIdentifier) }
        guard let dock else { return nil }
        dock.setMessagingTimeout(0.1)
        // Breadth-first, shallow: the switcher list sits one or two levels below the app.
        var level = [dock]
        for _ in 0..<3 {
            var next: [AXUIElement] = []
            for el in level {
                for child in el.children {
                    if child.subrole == "AXProcessSwitcherList" {
                        switcherList = child
                        return child
                    }
                    if child.role != kAXListRole as String { next.append(child) }   // skip the Dock's icon list
                }
            }
            if next.isEmpty { break }
            level = next
        }
        return nil
    }

    private func selectedChild(of list: AXUIElement) -> AXUIElement? {
        if let s = list.elements(AXAttr.selectedChildren).first { return s }
        return list.children.first { $0.bool("AXSelected") == true }
    }

    private func runningApp(for element: AXUIElement) -> NSRunningApplication? {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        if let url = element.url?.standardizedFileURL,
           let app = apps.first(where: { $0.bundleURL?.standardizedFileURL == url }) {
            return app
        }
        guard let title = element.title, !title.isEmpty else { return nil }
        return apps.first { $0.localizedName == title }
    }

    // MARK: Content

    private func load(_ app: NSRunningApplication) {
        picked = false
        let st = settings
        var wins = WindowFilters.isExcluded(app) ? [] : WindowManager.shared.windows(for: app, includeMinimized: st.includeMinimized)
        wins = WindowFilters.apply(wins)
        model.headerApp = app
        model.items = wins.map { SwitcherItem(window: $0) }
        model.selection = 0
        model.showsSelection = true
        model.showTrafficLights = st.showTrafficLights
        model.showBadges = true
        model.searching = false
        model.loadCachedImages()
        thumbnails.load(items: model.items, around: 0)
    }

    private func showPanel(above anchor: CGRect) {
        let screen = NSScreen.containing(cocoaPoint: anchor.center) ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        // Room between the native switcher's top and the top of the screen.
        let room = CGSize(width: visible.width * 0.96 - SwitcherMetrics.shadowMargin * 2,
                          height: max(160, visible.maxY - anchor.maxY - 8) - SwitcherMetrics.shadowMargin * 2)
        let metrics = SwitcherMetrics.make(count: model.items.count, style: .pill, baseWidth: CGFloat(settings.cardWidth),
                                           available: room, showPill: false, appHeader: true,
                                           spacingScale: CGFloat(Appearance.current.spacingScale))
        if metrics != model.metrics { model.metrics = metrics }
        // The panel's transparent shadow margin overlaps the gap, so its visible edge sits ~8pt
        // above the native switcher.
        let frame = PanelPlacement.frame(size: metrics.panelSize, anchor: anchor, edge: .bottom,
                                         gap: 8 - SwitcherMetrics.shadowMargin, screen: screen)
        ensureRoot()
        if !panel.isVisible {
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.present(frame: frame)
            lastFrame = frame
        } else if frame != lastFrame {
            panel.setFrame(frame, display: true)
            lastFrame = frame
        }
    }

    private func hidePanel() {
        if panel.isVisible { panel.dismiss() }
        lastFrame = .zero
    }

    private func ensureRoot() {
        let theme = Appearance.current.theme
        guard rootTheme != theme else { return }
        panel.setRoot(SwitcherRootView(model: model))
        rootTheme = theme
    }

    // MARK: Interaction

    private func step(_ delta: Int) {
        let n = model.items.count
        guard n > 0 else { return }
        model.selection = (model.selection + delta + n) % n
        picked = true
    }

    private func clicked(_ index: Int) {
        guard active, let item = model.items[switcherSafe: index] else { return }
        model.selection = index
        picked = true
        suppressed = true
        hidePanel()
        WindowManager.shared.focus(item.window)
    }

    private func cardButton(_ index: Int, _ button: SwitcherCardButton) {
        guard let item = model.items[switcherSafe: index] else { return }
        switch button {
        case .close:
            WindowManager.shared.close(item.window)
            model.items.remove(at: index)
            model.selection = min(model.selection, max(0, model.items.count - 1))
        case .minimize:
            WindowManager.shared.setMinimized(item.window, !item.window.isMinimized)
            model.items[index].window.isMinimized.toggle()
        case .zoom:
            clicked(index)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { WindowManager.shared.toggleFullscreen(item.window) }
        }
    }
}
