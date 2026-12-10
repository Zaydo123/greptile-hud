import AppKit
import SwiftUI

/// User-defined exclusions shared by previews, the switcher and the Hatch Dock.
struct FilterSettings: Codable, Equatable {
    /// Bundle identifiers whose windows are never shown.
    var excludedBundleIDs: [String] = []
    /// Windows whose title contains any of these (case-insensitive) are hidden.
    var excludedTitleKeywords: [String] = []
    var hideUntitledWindows = false
    /// Never treat these apps as having previews on Dock hover (e.g. Finder with only the desktop).
    var noPreviewBundleIDs: [String] = []
}

@MainActor
enum WindowFilters {
    static let store = PersistedStore(name: "filters", default: FilterSettings())

    static func isExcluded(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        return store.value.excludedBundleIDs.contains(id)
    }

    static func isExcluded(_ w: WindowInfo) -> Bool {
        let s = store.value
        if isExcluded(w.app) { return true }
        if s.hideUntitledWindows && w.title.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        let title = w.title.lowercased()
        return s.excludedTitleKeywords.contains { !$0.isEmpty && title.contains($0.lowercased()) }
    }

    static func apply(_ windows: [WindowInfo]) -> [WindowInfo] { windows.filter { !isExcluded($0) } }

    static func registerPane() {
        SettingsRegistry.register(SettingsPane(id: "filters", title: "Filters", symbol: "line.3.horizontal.decrease.circle.fill",
                                               color: .teal, section: .customization, order: 20,
                                               keywords: ["exclude", "hide", "ignore", "blacklist"]) {
            AnyView(FiltersPane())
        })
    }
}

struct FiltersPane: View {
    @ObservedObject private var store = WindowFilters.store
    @State private var newKeyword = ""

    var body: some View {
        SettingsPage(title: "Filters") {
            SettingsGroup(title: "Hidden apps", footer: "These apps never appear in previews, the window switcher or the Hatch Dock's running apps.") {
                BundleIDList(ids: $store.value.excludedBundleIDs)
            }
            SettingsGroup(title: "No Dock previews", footer: "Hovering these apps in the Dock shows nothing.") {
                BundleIDList(ids: $store.value.noPreviewBundleIDs)
            }
            SettingsGroup(title: "Window titles", footer: "Windows whose title contains any of these words are hidden.") {
                ForEach(store.value.excludedTitleKeywords, id: \.self) { kw in
                    HStack {
                        Text(kw)
                        Spacer()
                        Button { store.value.excludedTitleKeywords.removeAll { $0 == kw } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain)
                    }
                }
                HStack {
                    TextField("Add keyword", text: $newKeyword).onSubmit(addKeyword)
                    Button("Add", action: addKeyword).disabled(newKeyword.isEmpty)
                }
                ToggleRow(title: "Hide untitled windows", isOn: $store.value.hideUntitledWindows)
            }
        }
    }

    private func addKeyword() {
        let k = newKeyword.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty, !store.value.excludedTitleKeywords.contains(k) else { return }
        store.value.excludedTitleKeywords.append(k)
        newKeyword = ""
    }
}

/// Editable list of apps by bundle ID with a picker of running apps and an "Other…" chooser.
struct BundleIDList: View {
    @Binding var ids: [String]

    var body: some View {
        ForEach(ids, id: \.self) { id in
            HStack {
                AppIconView(app: NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
                            url: NSWorkspace.shared.urlForApplication(withBundleIdentifier: id), size: 20)
                Text(BundleIDList.name(for: id))
                Text(id).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { ids.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
            }
        }
        Menu("Add App") {
            ForEach(WindowManager.regularApps().filter { $0.bundleIdentifier != nil && !ids.contains($0.bundleIdentifier!) },
                    id: \.processIdentifier) { app in
                Button(app.localizedName ?? app.bundleIdentifier!) { ids.append(app.bundleIdentifier!) }
            }
            Divider()
            Button("Other…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                if panel.runAboveHUD() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier, !ids.contains(id) {
                    ids.append(id)
                }
            }
        }
        .fixedSize()
    }

    static func name(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }
}
