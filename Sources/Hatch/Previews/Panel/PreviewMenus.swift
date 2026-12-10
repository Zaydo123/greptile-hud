import AppKit

/// NSMenuItem that runs a closure.
final class PreviewMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = enabled
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}

/// Context menus for preview cards and the panel header.
@MainActor
enum PreviewMenus {
    static func windowMenu(for w: WindowInfo, perform: @escaping (_ hideFirst: Bool, _ action: @escaping () -> Void) -> Void) -> NSMenu {
        let wm = WindowManager.shared
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(PreviewMenuItem("Focus", symbol: "macwindow") { perform(true) { wm.focus(w) } })
        menu.addItem(PreviewMenuItem(w.isMinimized ? "Restore" : "Minimize", symbol: w.isMinimized ? "macwindow" : "minus.square") {
            perform(false) { wm.setMinimized(w, !w.isMinimized) }
        })
        menu.addItem(PreviewMenuItem("Close", symbol: "xmark.square") { perform(false) { wm.close(w) } })
        menu.addItem(PreviewMenuItem(w.isFullscreen ? "Exit Full Screen" : "Enter Full Screen",
                                     symbol: "arrow.up.left.and.arrow.down.right") { perform(true) { wm.toggleFullscreen(w) } })
        menu.addItem(.separator())

        let tile = NSMenuItem(title: "Tile", action: nil, keyEquivalent: "")
        tile.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
        let tileMenu = NSMenu()
        let groups: [[TilePosition]] = [
            [.leftHalf, .rightHalf, .topHalf, .bottomHalf],
            [.topLeft, .topRight, .bottomLeft, .bottomRight],
            [.leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds],
            [.maximize, .almostMaximize, .center],
        ]
        let covered = Set(groups.flatMap { $0 })
        let extra = TilePosition.allCases.filter { !covered.contains($0) }
        for (i, group) in (groups + (extra.isEmpty ? [] : [extra])).enumerated() {
            if i > 0 { tileMenu.addItem(.separator()) }
            for pos in group {
                tileMenu.addItem(PreviewMenuItem(pos.displayName, symbol: pos.symbolName) {
                    perform(true) {
                        wm.tile(w, pos)
                        wm.focus(w)
                    }
                })
            }
        }
        tile.submenu = tileMenu
        menu.addItem(tile)

        let others = NSScreen.screens.filter { $0 != w.screen }
        let move = NSMenuItem(title: "Move to Display", action: nil, keyEquivalent: "")
        move.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: nil)
        if others.isEmpty {
            move.isEnabled = false
        } else {
            let moveMenu = NSMenu()
            for screen in others {
                moveMenu.addItem(PreviewMenuItem(screen.localizedName, symbol: "display") {
                    perform(true) {
                        wm.move(w, to: screen)
                        wm.focus(w)
                    }
                })
            }
            move.submenu = moveMenu
        }
        menu.addItem(move)
        menu.addItem(.separator())

        let app = w.app
        let name = w.appName
        if app.isHidden {
            menu.addItem(PreviewMenuItem("Show \(name)", symbol: "eye") { perform(true) { app.unhide() } })
        } else {
            menu.addItem(PreviewMenuItem("Hide \(name)", symbol: "eye.slash") { perform(true) { wm.hide(app) } })
        }
        menu.addItem(PreviewMenuItem("Quit \(name)", symbol: "power") { perform(true) { wm.quit(app) } })
        menu.addItem(PreviewMenuItem("Force Quit \(name)", symbol: "exclamationmark.octagon") {
            perform(true) { wm.quit(app, force: true) }
        })
        return menu
    }

    static func appMenu(for app: NSRunningApplication, hasWindows: Bool, panelScreen: NSScreen?,
                        perform: @escaping (_ hideFirst: Bool, _ action: @escaping () -> Void) -> Void) -> NSMenu {
        let wm = WindowManager.shared
        let name = app.localizedName ?? "App"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(PreviewMenuItem("Minimize All", symbol: "minus.square", enabled: hasWindows) {
            perform(false) { wm.minimizeAll(of: app) }
        })
        menu.addItem(PreviewMenuItem("Restore All", symbol: "macwindow.on.rectangle", enabled: hasWindows) {
            perform(true) { wm.restoreAll(of: app) }
        })
        menu.addItem(PreviewMenuItem("Close All", symbol: "xmark.square", enabled: hasWindows) {
            perform(false) { wm.closeAll(of: app) }
        })
        menu.addItem(PreviewMenuItem("Gather Windows to This Display", symbol: "rectangle.3.group", enabled: hasWindows) {
            perform(true) { wm.gather(app, to: panelScreen) }
        })
        menu.addItem(.separator())
        menu.addItem(PreviewMenuItem(app.isHidden ? "Show" : "Hide", symbol: app.isHidden ? "eye" : "eye.slash") {
            perform(true) { if app.isHidden { app.unhide() } else { wm.hide(app) } }
        })
        menu.addItem(PreviewMenuItem("Quit \(name)", symbol: "power") { perform(true) { wm.quit(app) } })
        menu.addItem(PreviewMenuItem("Relaunch \(name)", symbol: "arrow.clockwise") { perform(true) { wm.relaunch(app) } })
        if let id = app.bundleIdentifier {
            menu.addItem(.separator())
            menu.addItem(PreviewMenuItem("Don’t Show Previews for \(name)", symbol: "eye.trianglebadge.exclamationmark") {
                perform(true) {
                    if !WindowFilters.store.value.noPreviewBundleIDs.contains(id) {
                        WindowFilters.store.value.noPreviewBundleIDs.append(id)
                    }
                }
            })
        }
        return menu
    }
}
