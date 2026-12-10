import AppKit
import ApplicationServices
import SwiftUI

/// One enabled menu command of an app.
struct DockMenuCommand: Identifiable, @unchecked Sendable {
    let id: Int
    let title: String
    /// Menu path above the item, e.g. ["File", "Export"].
    let path: [String]
    let shortcut: String
    let element: AXUIElement

    var pathText: String { path.joined(separator: " › ") }
}

/// "Search Menus…": walks an app's menu bar through Accessibility, fuzzy-filters the commands,
/// and presses the chosen one.
@MainActor
enum DockMenuSearch {
    static func present(for app: NSRunningApplication, anchor: CGRect, edge: ScreenEdge) {
        Services.previews?.hideImmediately()
        let model = DockMenuSearchModel(app: app)
        DockPopover.shared.show(id: "menu-search-\(app.processIdentifier)", anchor: anchor, edge: edge, acceptsKey: true) {
            DockMenuSearchView(model: model)
        }
        model.load()
    }

    /// Collects menu commands (runs off the main thread; AX calls are thread-safe).
    nonisolated static func collect(pid: pid_t) -> [DockMenuCommand] {
        let app = AXUIElement.application(pid)
        app.setMessagingTimeout(0.5)
        guard let bar = app.element(AXAttr.menuBar) else { return [] }
        var out: [DockMenuCommand] = []
        var nextID = 0
        let deadline = Date().addingTimeInterval(2.5)

        func walk(_ element: AXUIElement, path: [String], depth: Int) {
            guard depth < 7, out.count < 4000, Date() < deadline else { return }
            for child in element.children {
                let role = child.role ?? ""
                if role == kAXMenuRole as String {
                    walk(child, path: path, depth: depth + 1)
                    continue
                }
                guard role == kAXMenuItemRole as String || role == kAXMenuBarItemRole as String else { continue }
                let title = (child.title ?? "").trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty else { continue }
                let submenu = child.children.first { $0.role == kAXMenuRole as String }
                if let submenu {
                    walk(submenu, path: path + [title], depth: depth + 1)
                } else if role == kAXMenuItemRole as String, child.bool(AXAttr.enabled) ?? true {
                    out.append(DockMenuCommand(id: nextID, title: title, path: path, shortcut: shortcut(of: child), element: child))
                    nextID += 1
                }
            }
        }

        // Skip the Apple menu (first menu bar item).
        for (i, item) in bar.children.enumerated() where i > 0 {
            let title = item.title ?? ""
            for menu in item.children where menu.role == kAXMenuRole as String {
                walk(menu, path: [title], depth: 1)
            }
        }
        return out
    }

    nonisolated private static func shortcut(of el: AXUIElement) -> String {
        let mods = (el.value(AXAttr.menuItemCmdModifiers) as? NSNumber)?.intValue ?? 0
        var key = el.string(AXAttr.menuItemCmdChar) ?? ""
        if key.isEmpty, let glyph = (el.value(kAXMenuItemCmdGlyphAttribute as String) as? NSNumber)?.intValue {
            key = glyphs[glyph] ?? ""
        }
        guard !key.isEmpty else { return "" }
        if key == " " { key = "Space" }
        var s = ""
        if mods & 4 != 0 { s += "⌃" }
        if mods & 2 != 0 { s += "⌥" }
        if mods & 1 != 0 { s += "⇧" }
        if mods & 8 == 0 { s += "⌘" }
        return s + key.uppercased()
    }

    /// Carbon menu glyph codes for keys without a character.
    nonisolated private static let glyphs: [Int: String] = [
        0x02: "⇥", 0x04: "⌅", 0x09: "Space", 0x0A: "⌦", 0x0B: "↩", 0x17: "⌫", 0x1B: "⎋", 0x1C: "⌧",
        0x62: "⇞", 0x64: "←", 0x65: "→", 0x66: "↖", 0x68: "↑", 0x69: "↘", 0x6A: "↓", 0x6B: "⇟",
        0x6F: "F1", 0x70: "F2", 0x71: "F3", 0x72: "F4", 0x73: "F5", 0x74: "F6", 0x75: "F7",
        0x76: "F8", 0x77: "F9", 0x78: "F10", 0x79: "F11", 0x7A: "F12",
    ]
}

@MainActor
final class DockMenuSearchModel: ObservableObject {
    let app: NSRunningApplication
    @Published var commands: [DockMenuCommand] = []
    @Published var loading = true
    @Published var query = "" { didSet { selection = 0 } }
    @Published var selection = 0

    init(app: NSRunningApplication) { self.app = app }

    func load() {
        let pid = app.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async {
            let found = DockMenuSearch.collect(pid: pid)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.commands = found
                    self.loading = false
                }
            }
        }
    }

    var results: [DockMenuCommand] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return Array(commands.prefix(60)) }
        return commands
            .compactMap { c -> (DockMenuCommand, Int)? in
                guard let s = FuzzyMatch.bestScore(q, in: [c.title, c.pathText + " " + c.title]) else { return nil }
                // Prefer title matches over path matches.
                let bonus = FuzzyMatch.score(q, in: c.title) != nil ? 20 : 0
                return (c, s + bonus)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(60)
            .map(\.0)
    }

    func perform(_ command: DockMenuCommand) {
        DockPopover.shared.close()
        let app = self.app
        if app.isHidden { app.unhide() }
        app.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            DispatchQueue.global(qos: .userInitiated).async {
                command.element.setMessagingTimeout(1)
                _ = command.element.perform(kAXPressAction as String)
            }
        }
    }
}

struct DockMenuSearchView: View {
    @ObservedObject var model: DockMenuSearchModel
    @FocusState private var focused: Bool

    var body: some View {
        let results = model.results
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let icon = model.app.icon {
                    Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                }
                Text("Search \(model.app.localizedName ?? "App") Menus").font(.headline)
                Spacer()
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Type a command…", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit { if results.indices.contains(model.selection) { model.perform(results[model.selection]) } }
                    .compatArrowKeys(up: { move(-1, count: results.count) }, down: { move(1, count: results.count) })
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))

            Group {
                if model.loading {
                    HStack { ProgressView().controlSize(.small); Text("Reading menus…").foregroundStyle(.secondary) }
                        .frame(maxWidth: .infinity, minHeight: 60)
                } else if model.commands.isEmpty {
                    Text(Permissions.hasAccessibility ? "This app has no searchable menus." : "Hatch needs Accessibility permission to read menus.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
                } else if results.isEmpty {
                    Text("No matching commands").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(results.enumerated()), id: \.element.id) { i, c in
                                    row(c, selected: i == model.selection)
                                        .id(c.id)
                                        .onTapGesture { model.perform(c) }
                                        .onHover { if $0 { model.selection = i } }
                                }
                            }
                        }
                        .compatOnChange(of: model.selection) { _, new in
                            if results.indices.contains(new) { proxy.scrollTo(results[new].id) }
                        }
                    }
                    .frame(height: 300)
                }
            }
        }
        .frame(width: 420)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        model.selection = (model.selection + delta + count) % count
    }

    private func row(_ c: DockMenuCommand, selected: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(c.title).lineLimit(1)
                Text(c.pathText).font(.caption).foregroundStyle(selected ? .white.opacity(0.8) : .secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if !c.shortcut.isEmpty {
                Text(c.shortcut).font(.system(.callout, design: .rounded)).foregroundStyle(selected ? .white.opacity(0.85) : .secondary)
            }
        }
        .foregroundStyle(selected ? .white : .primary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Appearance.current.highlightColor : .clear))
        .contentShape(Rectangle())
    }
}
