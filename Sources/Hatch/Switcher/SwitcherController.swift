import AppKit
import Combine

/// The Alt-Tab style window switcher.
///
/// Keyboard handling lives entirely in the shared event tap: while the trigger's modifiers are
/// held every key press is swallowed and interpreted (see `SwitcherKeyInterpreter`), and
/// releasing the modifiers focuses the highlighted window. The panel itself never needs to be
/// key, except in sticky mode opened from the menu bar.
@MainActor
final class SwitcherController: SwitcherPresenting {
    private struct Session {
        let id: Int
        var scope: WindowScope
        /// Modifiers that keep the switcher open; releasing any of them commits.
        var holdModifiers: NSEvent.ModifierFlags
        var triggerKeyCode: UInt16?
        /// Stays open until a choice / Esc / click outside (menu, search, modifier-less trigger).
        var sticky: Bool
        var wantsKey: Bool
        var visible = false
        /// Hover only changes the selection after the pointer actually moves, so a pointer that
        /// happens to rest where the panel appears doesn't steal the highlight.
        var mouseMoved = false
        let screen: NSScreen
    }

    private let model = SwitcherModel()
    private let panel = HatchPanel(level: .popUpMenu)
    private lazy var thumbnails = SwitcherThumbnailLoader(model: model)
    private var session: Session?
    private var sessionCounter = 0
    /// All windows for the session in MRU order; `model.items` is this after search filtering.
    private var source: [SwitcherItem] = []
    private var tapID: UUID?
    private var swallowedKeyUps: Set<UInt16> = []
    private var showWork: DispatchWorkItem?
    private var reloadWork: DispatchWorkItem?
    private var generationSub: AnyCancellable?
    private var cancellables: Set<AnyCancellable> = []
    private var rootTheme: AppearanceSettings.Theme?

    private var settings: SwitcherSettings { SwitcherStores.switcher.value }

    init() {
        model.onSelect = { [weak self] i in self?.clicked(i) }
        model.onHover = { [weak self] i in self?.hovered(i) }
        model.onButton = { [weak self] i, button in self?.cardButton(i, button) }
    }

    func start() {
        guard tapID == nil else { return }
        tapID = InputTap.shared.addHandler(priority: 100) { [weak self] type, event in
            self?.handle(type, event) ?? false
        }
        // Keep the thumbnail cache warm for new windows so the switcher opens with images.
        WindowManager.shared.$generation
            .debounce(for: .seconds(1.5), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.warmThumbnails() }
            .store(in: &cancellables)
        SwitcherStores.switcher.$value.map(\.enabled).removeDuplicates()
            .sink { [weak self] enabled in if !enabled { self?.cancel() } }
            .store(in: &cancellables)
    }

    func stop() {
        if let tapID { InputTap.shared.removeHandler(tapID) }
        tapID = nil
        cancellables.removeAll()
        cancel()
    }

    // MARK: SwitcherPresenting

    func showSwitcher(scope: WindowScope) {
        begin(scope: scope, combo: nil, backward: false, sticky: true)
    }

    // MARK: Event tap

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .keyDown:
            return keyDown(event)
        case .keyUp:
            return swallowedKeyUps.remove(event.keyCode) != nil
        case .flagsChanged:
            flagsChanged(event)
            return false
        case .mouseMoved:
            if let s = session, s.visible, !s.mouseMoved { session?.mouseMoved = true }
            return false
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if let s = session, s.visible, !panel.frame.contains(Geometry.axToCocoa(event.location)) {
                cancel()
            }
            return false
        default:
            return false
        }
    }

    private func matchTrigger(code: UInt16, flags: NSEvent.ModifierFlags) -> (KeyCombo, WindowScope)? {
        let st = settings
        let candidates: [(KeyCombo?, WindowScope)] = [
            (st.trigger, .all),
            (st.currentAppShortcut.combo, .currentApp),
            (st.currentSpaceShortcut.combo, .currentSpace),
            (st.currentDisplayShortcut.combo, .currentDisplay),
        ]
        for (combo, scope) in candidates {
            guard let combo, let key = combo.keyCode, key == code else { continue }
            let mods = combo.modifierFlags
            if flags == mods || (!mods.contains(.shift) && flags == mods.union(.shift)) { return (combo, scope) }
        }
        return nil
    }

    private func keyDown(_ event: CGEvent) -> Bool {
        let code = event.keyCode
        let flags = event.modifierFlags.shortcutRelevant
        guard let s = session else {
            guard settings.enabled, let (combo, scope) = matchTrigger(code: code, flags: flags) else { return false }
            let backward = flags.contains(.shift) && !combo.modifierFlags.contains(.shift)
            begin(scope: scope, combo: combo, backward: backward, sticky: combo.modifierFlags.isEmpty)
            swallowedKeyUps.insert(code)
            return true
        }
        // The modifier release was missed (e.g. the tap was briefly disabled): finish first and
        // let this key through to the newly focused app.
        if !s.sticky && !flags.isSuperset(of: s.holdModifiers) {
            commit()
            return false
        }
        swallowedKeyUps.insert(code)

        if !model.searching, let (combo, scope) = matchTrigger(code: code, flags: flags) {
            let backward = flags.contains(.shift) && !combo.modifierFlags.contains(.shift)
            if scope != s.scope {
                session?.scope = scope
                session?.triggerKeyCode = combo.keyCode
                loadItems(backward: backward)
                showNow()
            } else {
                move(backward ? .left : .right)
            }
            return true
        }

        let extra = flags.subtracting(s.holdModifiers)
        let base = SwitcherKeyboard.character(for: code, shift: false) ?? ""
        let text = SwitcherKeyboard.typedText(event, flags: flags)
        let context = SwitcherKeyContext(triggerKeyCode: s.triggerKeyCode, searching: model.searching,
                                         typeToSearch: settings.searchActivation == .typing)
        let command = SwitcherKeyInterpreter.interpret(keyCode: code, modifiers: SwitcherKeyboard.modifiers(extra),
                                                       baseCharacter: base, text: text, context: context)
        perform(command)
        return true
    }

    private func flagsChanged(_ event: CGEvent) {
        guard let s = session, !s.sticky else { return }
        if !event.modifierFlags.shortcutRelevant.isSuperset(of: s.holdModifiers) { commit() }
    }

    private func perform(_ command: SwitcherKeyCommand) {
        switch command {
        case .next: move(.right)
        case .previous: move(.left)
        case .move(let d): move(d); showNow()
        case .select: commit()
        case .cancel: cancel()
        case .beginSearch(let text): beginSearch(text)
        case .endSearch: endSearch()
        case .insert(let text):
            model.query += text
            applySearch()
        case .deleteBackward:
            if model.query.isEmpty { endSearch() } else { model.query.removeLast(); applySearch() }
        case .command(let key): commandKey(key)
        case .fullScreen: act(.fullScreen)
        case .ignore: break
        }
    }

    // MARK: Session lifecycle

    private func begin(scope: WindowScope, combo: KeyCombo?, backward: Bool, sticky: Bool) {
        end()
        guard let screen = targetScreen() else { return }
        sessionCounter += 1
        session = Session(id: sessionCounter, scope: scope, holdModifiers: combo?.modifierFlags ?? [],
                          triggerKeyCode: combo?.keyCode, sticky: sticky, wantsKey: sticky, screen: screen)
        let st = settings
        model.searching = false
        model.query = ""
        model.searchHint = st.searchActivation == .slash ? "Press / to search windows…" : "Type to search windows…"
        model.showTrafficLights = st.showTrafficLights
        model.showBadges = st.showStateBadges
        model.showsSelection = true
        model.headerApp = nil
        loadItems(backward: backward)

        let delay = max(0, st.showDelayMs) / 1000
        if sticky || delay <= 0 {
            show()
        } else {
            let work = DispatchWorkItem { [weak self] in self?.show() }
            showWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func loadItems(backward: Bool) {
        guard let s = session else { return }
        source = buildItems(scope: s.scope)
        model.items = source
        model.selection = initialSelection(backward: backward)
        model.loadCachedImages()
        relayout()
        thumbnails.load(items: model.items, around: model.selection)
    }

    private func show() {
        showWork?.cancel()
        showWork = nil
        guard var s = session, !s.visible else { return }
        if !s.sticky && !SwitcherKeyboard.currentFlags.isSuperset(of: s.holdModifiers) {
            commit()   // released before we got here
            return
        }
        s.visible = true
        session = s
        ensureRoot()
        panel.acceptsKey = s.wantsKey
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.present(frame: panelFrame(for: s))
        generationSub = WindowManager.shared.$generation.dropFirst()
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }
    }

    /// Shows the panel right away if the open delay hasn't elapsed yet.
    private func showNow() {
        if let s = session, !s.visible { show() }
    }

    private func commit() {
        guard session != nil else { return }
        let target = model.selectedItem?.window
        end()
        if let target {
            DispatchQueue.main.async { WindowManager.shared.focus(target) }
        }
    }

    func cancel() {
        guard session != nil else { return }
        end()
    }

    private func end() {
        showWork?.cancel(); showWork = nil
        reloadWork?.cancel(); reloadWork = nil
        generationSub = nil
        thumbnails.cancel()
        let wasVisible = session?.visible ?? false
        session = nil
        if wasVisible || panel.isVisible {
            panel.dismiss()
            panel.acceptsKey = false
        }
        if model.searching { model.searching = false; model.query = "" }
    }

    private func ensureRoot() {
        let theme = Appearance.current.theme
        guard rootTheme != theme else { return }
        panel.setRoot(SwitcherRootView(model: model))
        rootTheme = theme
    }

    // MARK: Content

    private func buildItems(scope: WindowScope) -> [SwitcherItem] {
        let st = settings
        var wins = WindowManager.shared.allWindows(scope: scope, includeMinimized: st.includeMinimized,
                                                   includeHiddenApps: st.includeHiddenApps)
        wins = WindowFilters.apply(wins)
        if !st.includeOtherSpaces {
            wins.removeAll { !$0.isOnScreen && !$0.isMinimized && !$0.isAppHidden }
        }
        guard st.onePerApp else { return wins.map { SwitcherItem(window: $0) } }
        var order: [pid_t] = []
        var groups: [pid_t: [WindowInfo]] = [:]
        for w in wins {
            if groups[w.pid] == nil { order.append(w.pid) }
            groups[w.pid, default: []].append(w)
        }
        return order.compactMap { pid in
            guard let ws = groups[pid], let first = ws.first else { return nil }
            return SwitcherItem(window: ws.first { !$0.isMinimized } ?? first, windowCount: ws.count)
        }
    }

    /// Like macOS: the first press highlights the *previous* window, unless the most recent
    /// window isn't actually the one in front (e.g. the desktop is focused).
    private func initialSelection(backward: Bool) -> Int {
        let items = model.items
        guard items.count > 1 else { return 0 }
        if backward { return items.count - 1 }
        let first = items[0].window
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let firstIsCurrent = first.pid == front && first.isOnScreen && !first.isMinimized && !first.isAppHidden
        return firstIsCurrent ? 1 : 0
    }

    private func targetScreen() -> NSScreen? {
        if settings.screen == .active, let screen = activeWindowScreen() { return screen }
        return NSScreen.underMouse ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Screen of the frontmost app's frontmost window, via the window server (no AX round trip).
    private func activeWindowScreen() -> NSScreen? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
            return NSScreen.containing(axRect: rect)
        }
        return NSScreen.main
    }

    private func applySearch(keepID: CGWindowID? = nil, fallbackIndex: Int? = nil) {
        if model.searching && !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
            let order = SwitcherSearch.rank(model.query, fields: source.map { [$0.window.appName, $0.window.title] })
            model.items = order.map { source[$0] }
        } else {
            model.items = source
        }
        if let keepID, let i = model.items.firstIndex(where: { $0.id == keepID }) {
            model.selection = i
        } else if let fallbackIndex {
            model.selection = min(max(0, fallbackIndex), max(0, model.items.count - 1))
        } else {
            model.selection = 0
        }
        relayout()
    }

    private func relayout() {
        guard let s = session else { return }
        let st = settings
        let style: SwitcherCardStyle = st.layout == .list ? .list : (st.titleStyle == .embedded ? .embedded : .above)
        let visible = s.screen.visibleFrame
        let showPill = st.showSearchHint || model.searching
        let fraction = CGFloat(min(1, max(0.4, st.maxScreenFraction)))
        let available = CGSize(width: visible.width * fraction - SwitcherMetrics.shadowMargin * 2,
                               height: visible.height * fraction - SwitcherMetrics.shadowMargin * 2 - (showPill ? 52 : 0))
        let metrics = SwitcherMetrics.make(count: model.items.count, style: style, baseWidth: CGFloat(st.cardWidth),
                                           available: available, showPill: showPill,
                                           spacingScale: CGFloat(Appearance.current.spacingScale))
        if metrics != model.metrics { model.metrics = metrics }
        if s.visible {
            let frame = panelFrame(for: s)
            if panel.frame != frame { panel.setFrame(frame, display: true) }
        }
    }

    private func panelFrame(for s: Session) -> CGRect {
        let size = model.metrics.panelSize
        let visible = s.screen.visibleFrame
        return CGRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }

    /// Rebuilds the list after windows changed (keeps the highlighted window if it still exists).
    private func reload() {
        guard let s = session else { return }
        let keep = model.selectedItem?.id
        let index = model.selection
        source = buildItems(scope: s.scope)
        applySearch(keepID: keep, fallbackIndex: index)
        let missing = model.items.filter { model.images[$0.id] == nil }
        if !missing.isEmpty { thumbnails.load(items: missing, around: 0) }
    }

    private func scheduleReload() {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func warmThumbnails() {
        guard settings.enabled, session == nil, Permissions.hasScreenRecording else { return }
        let ids = WindowManager.onScreenWindowIDs().filter { Thumbnailer.shared.cached($0) == nil }.prefix(12)
        if !ids.isEmpty { Thumbnailer.shared.prefetch(Array(ids)) }
    }

    // MARK: Navigation & search

    private func move(_ direction: SwitcherDirection) {
        guard !model.items.isEmpty else { return }
        let next = SwitcherGridLayout.move(model.selection, direction, count: model.items.count, columns: model.metrics.columns)
        if next != model.selection { model.selection = next }
    }

    private func beginSearch(_ text: String) {
        guard session != nil else { return }
        // Typing needs both hands free: the switcher now stays open until Return / Esc / click.
        session?.sticky = true
        model.searching = true
        model.query = text
        applySearch()
        showNow()
    }

    private func endSearch() {
        let keep = model.selectedItem?.id
        model.searching = false
        model.query = ""
        applySearch(keepID: keep)
    }

    // MARK: Actions

    private func commandKey(_ key: String) {
        if let custom = settings.customActions.first(where: { $0.enabled && !$0.key.isEmpty && $0.key.lowercased() == key }) {
            act(custom.action)
            return
        }
        switch key {
        case "w": act(.close)
        case "m": act(.minimize)
        case "q": act(.quit)
        case "h": act(.hide)
        default: break
        }
    }

    private func act(_ action: SwitcherWindowAction) {
        guard let item = model.selectedItem else { return }
        let w = item.window
        if action.focusesWindow {
            end()
            DispatchQueue.main.async { SwitcherActions.perform(action, on: w) }
            return
        }
        SwitcherActions.perform(action, on: w)
        applyLocalChange(action, to: w)
        showNow()
        scheduleReload()
    }

    /// Updates the list immediately so the UI reacts before the window server catches up.
    private func applyLocalChange(_ action: SwitcherWindowAction, to w: WindowInfo) {
        let st = settings
        let index = model.selection
        switch action {
        case .close:
            source.removeAll { $0.id == w.id }
        case .minimize:
            let nowMinimized = !w.isMinimized
            if nowMinimized && !st.includeMinimized {
                source.removeAll { $0.id == w.id }
            } else if let i = source.firstIndex(where: { $0.id == w.id }) {
                source[i].window.isMinimized = nowMinimized
            }
        case .quit, .forceQuit:
            source.removeAll { $0.window.pid == w.pid }
        case .hide:
            if !st.includeHiddenApps { source.removeAll { $0.window.pid == w.pid } }
        default:
            return
        }
        applySearch(keepID: source.contains { $0.id == w.id } ? w.id : nil, fallbackIndex: index)
    }

    private func clicked(_ index: Int) {
        guard session?.visible == true, model.items.indices.contains(index) else { return }
        model.selection = index
        commit()
    }

    private func hovered(_ index: Int) {
        guard let s = session, s.visible, s.mouseMoved, settings.hoverToSelect,
              model.items.indices.contains(index), index != model.selection else { return }
        model.selection = index
    }

    private func cardButton(_ index: Int, _ button: SwitcherCardButton) {
        guard session != nil, model.items.indices.contains(index) else { return }
        model.selection = index
        switch button {
        case .close: act(.close)
        case .minimize: act(.minimize)
        case .zoom: act(.fullScreen)
        }
    }
}
