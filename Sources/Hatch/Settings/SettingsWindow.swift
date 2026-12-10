import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let selection = SettingsSelection()

    func show(pane: String? = nil) {
        if let pane { selection.paneID = pane }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Hatch Settings"
            w.titlebarAppearsTransparent = true
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 760, height: 520)
            w.contentView = NSHostingView(rootView: SettingsRootView(selection: selection))
            w.center()
            window = w
        }
        // Settings is the one place Hatch behaves like a regular app (Dock icon + menu while open).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        }
    }
}

@MainActor
final class SettingsSelection: ObservableObject {
    @Published var paneID: String? = "general"
}

struct SettingsRootView: View {
    @ObservedObject var selection: SettingsSelection
    @ObservedObject private var appearance = Appearance.store
    @State private var search = ""

    private var panes: [SettingsPane] {
        guard !search.isEmpty else { return SettingsRegistry.panes }
        return SettingsRegistry.panes.filter { FuzzyMatch.bestScore(search, in: [$0.title] + $0.keywords) != nil }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection.paneID) {
                ForEach(SettingsSection.allCases) { section in
                    let items = panes.filter { $0.section == section }
                    if !items.isEmpty {
                        Section(section.title) {
                            ForEach(items) { pane in
                                Label { Text(pane.title) } icon: {
                                    Image(systemName: pane.symbol).foregroundStyle(pane.color)
                                }
                                .tag(pane.id as String?)
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search settings…")
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            if let pane = SettingsRegistry.panes.first(where: { $0.id == selection.paneID }) {
                pane.content()
            } else {
                Text("Select a section").foregroundStyle(.secondary)
            }
        }
        .preferredColorScheme(appearance.value.theme.colorScheme)
        .frame(minWidth: 760, minHeight: 520)
    }
}
