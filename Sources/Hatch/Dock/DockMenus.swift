import AppKit

/// Closure target for menu items (kept alive by the item's `representedObject`).
private final class DockMenuAction: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run(_ sender: Any?) { handler() }
}

private extension NSMenu {
    @discardableResult
    func add(_ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true,
             _ handler: @escaping () -> Void) -> NSMenuItem {
        let action = DockMenuAction(handler)
        let item = NSMenuItem(title: title, action: #selector(DockMenuAction.run(_:)), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        addItem(item)
        return item
    }

    func header(_ title: String) {
        if #available(macOS 14.0, *) {
            addItem(NSMenuItem.sectionHeader(title: title))
        } else {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            addItem(item)
        }
    }

    func submenu(_ title: String, symbol: String? = nil) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        item.submenu = sub
        addItem(item)
        return sub
    }
}

extension DockWindowController {
    func showMenu(at p: CGPoint, event: NSEvent, in view: NSView) {
        let index = model.entryIndex(at: p)
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let index, index < model.entries.count {
            buildMenu(menu, for: model.entries[index], index: index)
        } else {
            buildBackgroundMenu(menu)
        }
        guard menu.numberOfItems > 0 else { return }
        Services.previews?.hideImmediately()
        DockPopover.shared.close()
        model.menuOpen = true
        model.pressedEntry = nil
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        model.menuOpen = false
        pointerMoved(NSEvent.mouseLocation)
    }

    private var manager: DockProfileManager { DockProfileManager.shared }

    private func buildMenu(_ menu: NSMenu, for entry: DockEntry, index: Int) {
        switch entry.kind {
        case .running:
            buildAppMenu(menu, entry: entry)
        case .profileButton:
            buildProfileMenu(menu, anchor: entryScreenRect(index))
        case .widgets:
            buildWidgetMenu(menu, entry: entry)
        case .sectionSeparator:
            buildBackgroundMenu(menu)
        case .item:
            guard let item = entry.item else { return }
            switch item.kind {
            case .app: buildAppMenu(menu, entry: entry)
            case .folder, .file:
                guard let url = item.fileURL else { break }
                menu.add("Open", symbol: "arrow.up.forward.app") { NSWorkspace.shared.open(url) }
                menu.add("Show in Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                if item.kind == .folder, Services.previews != nil {
                    menu.add("Browse", symbol: "rectangle.stack") { [weak self] in
                        guard let self else { return }
                        Services.previews?.showFolder(url, anchor: self.entryScreenRect(index), edge: self.edge)
                    }
                }
                menu.addItem(.separator())
                addRemove(menu, item)
            case .link:
                if let url = item.linkURL {
                    menu.add("Open", symbol: "safari") { NSWorkspace.shared.open(url) }
                    menu.add("Copy Link", symbol: "link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                    menu.addItem(.separator())
                }
                addRemove(menu, item)
            case .group:
                let apps = item.apps ?? []
                menu.add("Show Group", symbol: "square.grid.2x2") { [weak self] in
                    guard let self else { return }
                    self.showGroup(item, anchor: self.entryScreenRect(index))
                }
                if !apps.isEmpty {
                    menu.add("Open All Apps", symbol: "arrow.up.forward.app") {
                        for ref in apps {
                            if let url = ref.url { NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) }
                        }
                    }
                }
                menu.addItem(.separator())
                addRemove(menu, item)
            case .tray:
                menu.add("Show File Tray", symbol: "tray.full") { [weak self] in
                    guard let self else { return }
                    self.showTray(item, anchor: self.entryScreenRect(index))
                }
                if !(item.files ?? []).isEmpty {
                    menu.add("Clear Tray", symbol: "xmark.circle") { [weak self] in
                        guard let pid = self?.profileID else { return }
                        DockProfileManager.shared.updateItem(item.id, in: pid) { $0.files = [] }
                    }
                }
                menu.addItem(.separator())
                addRemove(menu, item)
            case .trash:
                menu.add("Open", symbol: "trash") { DockFileActions.openTrash() }
                menu.add("Empty Trash…", symbol: "trash.slash") { DockFileActions.emptyTrashWithConfirmation() }
                menu.addItem(.separator())
                addRemove(menu, item)
            case .separator, .spacer, .flexibleSpacer:
                addRemove(menu, item)
            }
        }
    }

    private func addRemove(_ menu: NSMenu, _ item: DockItem) {
        menu.add("Remove from Dock", symbol: "minus.circle") { [weak self] in
            guard let pid = self?.profileID else { return }
            DockProfileManager.shared.remove(item.id, from: pid)
        }
    }

    // MARK: App menu

    private func buildAppMenu(_ menu: NSMenu, entry: DockEntry) {
        let app = entry.app
        let url = entry.appURL ?? app?.bundleURL

        if let app {
            let windows = WindowFilters.apply(WindowManager.shared.windows(for: app))
            if !windows.isEmpty {
                menu.header("Windows")
                for w in windows.prefix(20) {
                    let title = w.displayTitle.count > 60 ? String(w.displayTitle.prefix(57)) + "…" : w.displayTitle
                    let item = menu.add(title, symbol: w.isMinimized ? "minus.square" : (w.isOnScreen ? "macwindow" : "rectangle.on.rectangle")) {
                        WindowManager.shared.focus(w)
                    }
                    if w.isMinimized { item.toolTip = "Minimized" }
                }
                menu.addItem(.separator())
            }
        }

        let pinnedItem: DockItem? = { if case .item = entry.kind { return entry.item }; return nil }()
        if let pinnedItem {
            menu.add("Remove from Dock", symbol: "pin.slash") { [weak self] in
                guard let pid = self?.profileID else { return }
                DockProfileManager.shared.remove(pinnedItem.id, from: pid)
            }
        } else if let url {
            menu.add("Keep in Dock", symbol: "pin") { [weak self] in
                guard let self, let pid = self.profileID, let profile = self.manager.profile(pid) else { return }
                self.manager.insert(.app(url), at: DockLocation(section: .items, index: profile.items.count), in: pid)
            }
        }
        if let url {
            let path = url.standardizedFileURL.path
            let atLogin = model.settings.loginItemPaths.contains(path)
            menu.add("Open at Login", symbol: "power", checked: atLogin) { DockLoginItems.set(path: path, enabled: !atLogin) }
            menu.add("Show in Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        menu.addItem(.separator())

        guard let app else {
            if let url {
                menu.add("Open", symbol: "arrow.up.forward.app") { [weak self] in
                    self?.model.startBounce(entryID: entry.id, app: nil)
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                }
            }
            return
        }

        menu.add("Search Menus…", symbol: "magnifyingglass") { [weak self] in
            guard let self, let i = self.model.entries.firstIndex(where: { $0.id == entry.id }) else { return }
            DockMenuSearch.present(for: app, anchor: self.entryScreenRect(i), edge: self.edge)
        }
        menu.addItem(.separator())
        if app.isHidden {
            menu.add("Unhide", symbol: "eye") { app.unhide() }
        } else {
            menu.add("Hide", symbol: "eye.slash") { WindowManager.shared.hide(app) }
        }
        menu.add("Minimize All", symbol: "arrow.down.right.and.arrow.up.left") { WindowManager.shared.minimizeAll(of: app) }
        menu.add("Restore All", symbol: "arrow.up.left.and.arrow.down.right") { WindowManager.shared.restoreAll(of: app) }
        menu.add("Close All", symbol: "xmark.square") { WindowManager.shared.closeAll(of: app) }
        if NSScreen.screens.count > 1 {
            let target = screen
            menu.add("Gather Windows to This Display", symbol: "rectangle.on.rectangle.angled") {
                WindowManager.shared.gather(app, to: target)
            }
        }
        menu.addItem(.separator())
        menu.add("Relaunch", symbol: "arrow.clockwise") { [weak self] in
            self?.model.startBounce(entryID: entry.id, app: nil)
            WindowManager.shared.relaunch(app)
        }
        menu.add("Quit", symbol: "xmark.circle") { WindowManager.shared.quit(app) }
        let force = menu.add("Force Quit", symbol: "exclamationmark.octagon") { WindowManager.shared.quit(app, force: true) }
        force.isAlternate = true
        force.keyEquivalentModifierMask = [.option]
    }

    // MARK: Other menus

    private func buildProfileMenu(_ menu: NSMenu, anchor: CGRect) {
        menu.header("Profiles")
        for p in manager.profiles {
            let item = menu.add(p.name, symbol: p.symbol, checked: p.id == model.profileID) { [weak self] in
                self?.manager.activate(p.id)
            }
            if let combo = p.shortcut { item.toolTip = combo.display }
        }
        menu.addItem(.separator())
        menu.add("Control Center", symbol: "switch.2") { [weak self] in
            guard let self, let i = self.model.entries.firstIndex(where: { $0.kind == .profileButton }) else { return }
            self.click(entryIndex: i, modifiers: [])
        }
        menu.add("Edit Profiles…", symbol: "slider.horizontal.3") { SettingsWindowController.shared.show(pane: "dock-profiles") }
    }

    private func buildWidgetMenu(_ menu: NSMenu, entry: DockEntry) {
        let page = min(model.widgetPages[entry.id] ?? 0, max(0, entry.widgets.count - 1))
        if entry.widgets.count > 1 {
            menu.add("Next Widget", symbol: "chevron.forward") { [weak self] in self?.model.pageWidgets(entry.id, by: 1) }
            menu.add("Previous Widget", symbol: "chevron.backward") { [weak self] in self?.model.pageWidgets(entry.id, by: -1) }
            menu.addItem(.separator())
        }
        if entry.widgets.indices.contains(page) {
            let instance = entry.widgets[page]
            let name = WidgetRegistry.descriptor(instance.widgetID)?.name ?? "Widget"
            menu.add("Remove \(name)", symbol: "minus.circle") { [weak self] in
                guard let pid = self?.profileID else { return }
                DockProfileManager.shared.update(pid) { p in
                    p.leadingWidgets.removeAll { $0.id == instance.id }
                    p.trailingWidgets.removeAll { $0.id == instance.id }
                }
            }
        }
        menu.add("Edit Widgets…", symbol: "square.grid.3x3") { SettingsWindowController.shared.show(pane: "dock-widgets") }
    }

    private func buildBackgroundMenu(_ menu: NSMenu) {
        let store = DockStores.settings
        let s = store.value
        menu.add("Magnification", checked: s.magnification != .off) {
            store.value.magnification = store.value.magnification == .off ? .normal : .off
        }
        menu.add("Automatically Hide", checked: s.autoHide == .always) {
            store.value.autoHide = store.value.autoHide == .always ? .off : .always
        }
        let position = menu.submenu("Position on Screen", symbol: "rectangle.dock")
        for edge in ScreenEdge.allCases {
            position.add(edge.displayName, checked: self.edge == edge) { [weak self] in
                guard let self else { return }
                if store.value.displays[self.screenID]?.edge != nil {
                    store.value.displays[self.screenID]?.edge = edge
                } else {
                    store.value.edge = edge
                }
            }
        }
        let layout = menu.submenu("Layout", symbol: "rectangle.split.3x1")
        for style in DockSettings.LayoutStyle.allCases {
            layout.add(style.displayName, checked: s.layout == style) { store.value.layout = style }
        }
        if manager.profiles.count > 1 {
            let profiles = menu.submenu("Profile", symbol: "person.crop.rectangle.stack")
            for p in manager.profiles {
                profiles.add(p.name, symbol: p.symbol, checked: p.id == model.profileID) { [weak self] in self?.manager.activate(p.id) }
            }
        }
        menu.addItem(.separator())
        menu.add("Dock Settings…", symbol: "gearshape") { SettingsWindowController.shared.show(pane: "dock") }
    }
}

/// "Open at Login" for other apps, via System Events login items (asks for Automation access
/// the first time). Hatch keeps its own record of what it added, so the checkmark is instant.
@MainActor
enum DockLoginItems {
    static func set(path: String, enabled: Bool) {
        let quoted = DockScript.quote(path)
        let script = enabled
            ? "tell application \"System Events\" to make login item at end with properties {path:\(quoted), hidden:false}"
            : "tell application \"System Events\" to delete (every login item whose path is \(quoted))"
        DockScript.run(script) { ok in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard ok else { NSSound.beep(); return }
                    var paths = DockStores.settings.value.loginItemPaths
                    paths.removeAll { $0 == path }
                    if enabled { paths.append(path) }
                    DockStores.settings.value.loginItemPaths = paths
                }
            }
        }
    }
}
