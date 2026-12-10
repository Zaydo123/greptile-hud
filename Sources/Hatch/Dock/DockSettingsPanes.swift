import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum DockSettingsPanes {
    static func register() {
        SettingsRegistry.register(SettingsPane(id: "dock", title: "Hatch Dock", symbol: "dock.rectangle", color: .blue,
                                               section: .features, order: 40,
                                               keywords: ["dock", "taskbar", "magnification", "auto-hide", "autohide", "icon size",
                                                          "badge", "indicator", "display", "replace", "hide macos dock"]) {
            AnyView(DockMainPane())
        })
        SettingsRegistry.register(SettingsPane(id: "dock-profiles", title: "Dock Profiles", symbol: "person.crop.rectangle.stack.fill",
                                               color: .purple, section: .features, order: 41,
                                               keywords: ["profile", "appsense", "items", "pinned", "folder", "link", "spacer",
                                                          "group", "file tray", "trash", "import"]) {
            AnyView(DockProfilesPane())
        })
        SettingsRegistry.register(SettingsPane(id: "dock-widgets", title: "Dock Widgets", symbol: "square.grid.3x3.fill",
                                               color: .orange, section: .features, order: 42,
                                               keywords: ["widget", "stack", "clock", "calendar", "weather"]) {
            AnyView(DockWidgetsPane())
        })
    }
}

// MARK: - Hatch Dock pane

struct DockMainPane: View {
    @ObservedObject private var store = DockStores.settings
    @ObservedObject private var backup = NativeDockBackupFile.shared
    @ObservedObject private var profiles = DockStores.profiles

    var body: some View {
        SettingsPage(title: "Hatch Dock") {
            SettingsGroup(title: "Dock", footer: "A full replacement for the macOS Dock with profiles, widgets, app groups and a File Tray. Off by default.") {
                Toggle(isOn: $store.value.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable the Hatch Dock").font(.headline)
                        Text("Shows Hatch's dock on your displays.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                Divider()
                ToggleRow(title: "Hide the macOS Dock while the Hatch Dock is on", isOn: $store.value.hideNativeDock)
                    .disabled(!store.value.enabled)
                nativeDockExplanation
            }

            SettingsGroup(title: "Placement") {
                PickerRow(title: "Layout", selection: $store.value.layout, options: DockSettings.LayoutStyle.allCases) { Text($0.displayName) }
                PickerRow(title: "Position", selection: $store.value.edge, options: ScreenEdge.allCases) { Text($0.displayName) }
                PickerRow(title: "Show on", selection: $store.value.displayMode, options: DockSettings.DisplayMode.allCases) { Text($0.displayName) }
                Divider()
                DockDisplaysEditor(store: store, profiles: profiles.value.profiles)
            }

            SettingsGroup(title: "Size") {
                SliderRow(title: "Icon size", value: $store.value.iconSize, range: 24...128, step: 1, unit: "pt")
                SliderRow(title: "Spacing", value: $store.value.spacing, range: 0...24, step: 1, unit: "pt")
                SliderRow(title: "Padding", value: $store.value.padding, range: 2...24, step: 1, unit: "pt")
                if store.value.layout == .floating {
                    SliderRow(title: "Distance from screen edge", value: $store.value.edgeInset, range: 0...40, step: 1, unit: "pt")
                }
            }

            SettingsGroup(title: "Magnification", footer: "Hover over the preview to try it.") {
                PickerRow(title: "Style", selection: $store.value.magnification, options: DockMagnificationMode.allCases) { Text($0.displayName) }
                if store.value.magnification != .off {
                    SliderRow(title: "Magnified size", value: Binding(get: { max(store.value.magnifiedSize, store.value.iconSize) },
                                                                      set: { store.value.magnifiedSize = $0 }),
                              range: store.value.iconSize...max(store.value.iconSize + 1, 200), step: 1, unit: "pt")
                    if store.value.magnification != .bounce {
                        SliderRow(title: "Wave reach", value: $store.value.waveReach, range: 1...6, step: 0.1, unit: "icons", format: "%.1f")
                    }
                }
                DockMagnificationPreview(settings: store.value)
            }

            SettingsGroup(title: "Auto-hide") {
                PickerRow(title: "Hide the dock", selection: $store.value.autoHide, options: DockSettings.AutoHide.allCases) { Text($0.displayName) }
                if store.value.autoHide != .off {
                    SliderRow(title: "Reveal delay", value: $store.value.revealDelay, range: 0...2, step: 0.05, unit: "s", format: "%.2f")
                }
                ToggleRow(title: "Auto-hide over full-screen apps", help: "Slides away when a full-screen window is in front; push the pointer to the edge to bring it back.",
                          isOn: $store.value.hideInFullScreen)
            }

            SettingsGroup(title: "Indicators & labels") {
                PickerRow(title: "Running indicator", selection: $store.value.indicator, options: DockSettings.Indicator.allCases) { Text($0.displayName) }
                ToggleRow(title: "Show name labels on hover", isOn: $store.value.showLabels)
                ToggleRow(title: "Show notification badges", help: "Mirrored from the macOS Dock (works while it's hidden).", isOn: $store.value.showBadges)
                ToggleRow(title: "Show separators", isOn: $store.value.showSeparators)
                ToggleRow(title: "Bounce apps while they launch", isOn: $store.value.bounceOnLaunch)
            }

            SettingsGroup(title: "Behaviour") {
                ToggleRow(title: "Show running apps that aren't pinned", isOn: $store.value.showRunningApps)
                ToggleRow(title: "Show the profile button (opens Control Center)", isOn: $store.value.showProfileButton)
                ToggleRow(title: "Show window previews on hover", help: "Uses Hatch's Dock previews when that feature is on.", isOn: $store.value.hoverPreviews)
                ToggleRow(title: "Browse folders on hover", isOn: $store.value.hoverFolders)
                PickerRow(title: "Clicking the frontmost app", selection: $store.value.frontmostClick,
                          options: DockSettings.FrontmostClick.allCases, segmented: false) { Text($0.displayName) }
                Text("Tips: ⌘-click shows an item in Finder, ⌥-click hides other apps, drag items off the dock to remove them, and drop files on apps, folders, the File Tray or the Trash.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var nativeDockExplanation: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Fully reversible. Hatch saves your macOS Dock's auto-hide settings, then turns auto-hide on with a very long delay so it never pops up. Your original settings come back when you turn this off, disable the Hatch Dock, or quit Hatch — and on the next launch if Hatch ever quits unexpectedly. The macOS Dock restarts briefly when this changes.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if backup.value.hiddenByHatch {
                HStack(spacing: 8) {
                    Label("The macOS Dock is hidden by Hatch", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                    Spacer()
                    Button("Restore macOS Dock Now") { store.value.hideNativeDock = false }
                        .controlSize(.small)
                }
            }
        }
    }
}

/// Per-display enable / edge / profile.
private struct DockDisplaysEditor: View {
    @ObservedObject var store: PersistedStore<DockSettings>
    let profiles: [DockProfile]

    var body: some View {
        let screens = NSScreen.screens
        VStack(alignment: .leading, spacing: 10) {
            Text("Displays").font(.subheadline.weight(.semibold))
            ForEach(Array(screens.enumerated()), id: \.element.stableID) { i, screen in
                let id = screen.stableID
                let allMode = store.value.displayMode == .allDisplays
                HStack(spacing: 10) {
                    Toggle("", isOn: binding(id, \.enabled, default: true))
                        .labelsHidden()
                        .disabled(!allMode)
                        .opacity(allMode ? 1 : (i == 0 ? 1 : 0.4))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(screen.localizedName).lineLimit(1)
                        Text(i == 0 ? "Main display" : (allMode ? "" : "No dock (main display only)"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: edgeBinding(id)) {
                        Text("Default edge").tag(ScreenEdge?.none)
                        ForEach(ScreenEdge.allCases) { Text($0.displayName).tag(ScreenEdge?.some($0)) }
                    }
                    .labelsHidden().fixedSize()
                    Picker("", selection: profileBinding(id)) {
                        Text("Active profile").tag(UUID?.none)
                        ForEach(profiles) { p in Label(p.name, systemImage: p.symbol).tag(UUID?.some(p.id)) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
        }
    }

    private func config(_ id: String) -> DockDisplayConfig { store.value.displays[id] ?? DockDisplayConfig() }

    private func binding<T>(_ id: String, _ key: WritableKeyPath<DockDisplayConfig, T>, default: T) -> Binding<T> {
        Binding(get: { config(id)[keyPath: key] }, set: { v in
            var c = config(id)
            c[keyPath: key] = v
            store.value.displays[id] = c
        })
    }

    private func edgeBinding(_ id: String) -> Binding<ScreenEdge?> { binding(id, \.edge, default: nil) }
    private func profileBinding(_ id: String) -> Binding<UUID?> { binding(id, \.profileID, default: nil) }
}

/// Live strip of icons using the real magnification math.
struct DockMagnificationPreview: View {
    let settings: DockSettings
    @State private var pointer: CGFloat?
    @State private var icons: [NSImage] = []

    private let icon: CGFloat = 40
    private let gap: CGFloat = 5

    var body: some View {
        let maxScale = max(1, settings.magnifiedSize / max(settings.iconSize, 1))
        let slots = icons.map { _ in DockSlot(length: Double(icon)) }
        let natural = DockLayoutEngine.naturalLength(slots, spacing: Double(gap))
        let width: CGFloat = 520
        let base = DockLayoutEngine.baseLayout(slots, spacing: Double(gap), origin: (Double(width) - natural) / 2)
        let hovered = pointer.flatMap { DockLayoutEngine.slotIndex(at: Double($0), in: base, spacing: Double(gap)) }
        let scales = DockMagnifier.targetScales(centers: base.centers, magnifies: slots.map(\.magnifies),
                                                pointer: pointer.map(Double.init), hovered: hovered, iconSize: Double(icon),
                                                maxScale: Double(maxScale), reach: settings.waveReach, mode: settings.magnification)
        let laid = settings.magnification.affectsLayout
            ? DockLayoutEngine.magnify(base, scales: scales, pointer: pointer.map(Double.init), spacing: Double(gap))
            : base
        let height = icon * CGFloat(maxScale) + 24
        let bounce = settings.magnification == .bounce
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(0.07))
                .frame(width: CGFloat(base.contentEnd - base.contentStart) + 20, height: icon + 16)
                .position(x: width / 2, y: height - (icon + 16) / 2)
            ForEach(Array(icons.enumerated()), id: \.offset) { i, image in
                let s = CGFloat(scales[i])
                let side = icon * s
                let mid = CGFloat(laid.center(i))
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: side, height: side)
                    .position(x: mid, y: height - 8 - side / 2)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let p): pointer = p.x
            case .ended: pointer = nil
            }
        }
        .animation(bounce ? .spring(response: 0.3, dampingFraction: 0.45) : .interactiveSpring(response: 0.16, dampingFraction: 0.9),
                   value: pointer)
        .frame(maxWidth: .infinity)
        .onAppear(perform: loadIcons)
        .accessibilityHidden(true)
    }

    private func loadIcons() {
        guard icons.isEmpty else { return }
        var list = WindowManager.regularApps().compactMap(\.icon).prefix(9).map { $0 }
        let fallbacks = ["/System/Library/CoreServices/Finder.app", "/System/Applications/Safari.app", "/Applications/Safari.app",
                         "/System/Applications/Mail.app", "/System/Applications/Notes.app", "/System/Applications/Music.app",
                         "/System/Applications/Calendar.app", "/System/Applications/Photos.app", "/System/Applications/Maps.app"]
        for path in fallbacks where list.count < 9 && FileManager.default.fileExists(atPath: path) {
            list.append(NSWorkspace.shared.icon(forFile: path))
        }
        icons = list
    }
}

// MARK: - Profiles pane

private let dockProfileSymbols = [
    "house", "briefcase", "hammer", "paintbrush", "pencil.and.ruler", "terminal", "chevron.left.forwardslash.chevron.right",
    "gamecontroller", "music.note", "film", "camera", "book", "graduationcap", "cart", "airplane", "globe", "heart", "star",
    "bolt", "leaf", "moon", "sun.max", "person", "person.2", "square.grid.2x2", "sparkles", "cup.and.saucer", "flame",
]

struct DockProfilesPane: View {
    @ObservedObject private var store = DockStores.profiles
    @ObservedObject private var settings = DockStores.settings
    @ObservedObject private var manager = DockProfileManager.shared
    @State private var selectedID: UUID?

    private var selected: DockProfile? {
        store.value.profiles.first { $0.id == selectedID } ?? store.value.profiles.first
    }

    var body: some View {
        SettingsPage(title: "Dock Profiles") {
            SettingsGroup(title: "Profiles", footer: "Switch profiles from the dock's profile button, the menu bar, a shortcut, or automatically with AppSense.") {
                ForEach(Array(store.value.profiles.enumerated()), id: \.element.id) { i, p in
                    profileRow(p, index: i)
                }
                HStack {
                    Menu {
                        Button("Empty Profile") { selectedID = manager.addProfile(name: "New Profile") }
                        Button("From the macOS Dock") { selectedID = manager.addProfile(name: "macOS Dock", symbol: "dock.rectangle", importFromDock: true) }
                    } label: { Label("New Profile", systemImage: "plus") }
                    .fixedSize()
                    if let p = selected {
                        Button("Duplicate") { selectedID = manager.duplicate(p.id) }
                        Button("Delete", role: .destructive) { confirmDelete(p) }
                            .disabled(store.value.profiles.count <= 1)
                    }
                }
            }
            .onAppear { manager.ensureInitialProfile() }

            if let p = selected {
                DockProfileEditor(profileID: p.id)
                    .id(p.id)
            }
        }
    }

    private func profileRow(_ p: DockProfile, index: Int) -> some View {
        let isSelected = p.id == selected?.id
        return HStack(spacing: 10) {
            Image(systemName: p.symbol).frame(width: 22).foregroundStyle(isSelected ? Color.accentColor : .secondary)
            Text(p.name).fontWeight(isSelected ? .semibold : .regular)
            if p.id == manager.activeProfileID {
                Text("Active").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.green.opacity(0.2)))
            }
            if !p.appSense.isEmpty {
                Image(systemName: "wand.and.stars").font(.caption).foregroundStyle(.secondary).help("AppSense")
            }
            Spacer()
            if let combo = p.shortcut { Text(combo.display).font(.caption).foregroundStyle(.secondary) }
            Button("Activate") { manager.activate(p.id) }
                .controlSize(.small)
                .disabled(p.id == manager.activeProfileID)
            Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless).disabled(index == 0)
            Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.borderless).disabled(index == store.value.profiles.count - 1)
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Color.accentColor.opacity(0.12) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { selectedID = p.id }
    }

    private func move(_ index: Int, by delta: Int) {
        let to = index + delta
        guard store.value.profiles.indices.contains(to) else { return }
        store.value.profiles.swapAt(index, to)
    }

    private func confirmDelete(_ p: DockProfile) {
        let alert = NSAlert()
        alert.messageText = "Delete the profile “\(p.name)”?"
        alert.informativeText = "Its items and widgets will be removed. This can't be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runAboveHUD() == .alertFirstButtonReturn else { return }
        manager.delete(p.id)
        selectedID = store.value.profiles.first?.id
    }
}

private struct DockProfileEditor: View {
    let profileID: UUID
    @ObservedObject private var store = DockStores.profiles
    @ObservedObject private var settings = DockStores.settings
    private var manager: DockProfileManager { DockProfileManager.shared }

    private var profile: DockProfile? { store.value.profiles.first { $0.id == profileID } }

    private func binding<T>(_ key: WritableKeyPath<DockProfile, T>, default def: T) -> Binding<T> {
        Binding(get: { profile?[keyPath: key] ?? def }, set: { v in manager.update(profileID) { $0[keyPath: key] = v } })
    }

    var body: some View {
        if let profile {
            SettingsGroup(title: "Profile") {
                HStack {
                    Text("Name")
                    Spacer()
                    TextField("Name", text: binding(\.name, default: "")).frame(width: 220)
                }
                HStack {
                    Text("Symbol")
                    Spacer()
                    Menu {
                        ForEach(dockProfileSymbols, id: \.self) { s in
                            Button { manager.update(profileID) { $0.symbol = s } } label: { Label(s, systemImage: s) }
                        }
                    } label: { Image(systemName: profile.symbol) }
                    .fixedSize()
                }
                ShortcutRow(title: "Shortcut", combo: binding(\.shortcut, default: nil), help: "Switches to this profile from anywhere.")
            }

            SettingsGroup(title: "Items", footer: "Apps, groups and links sit first, followed by running apps; folders, the File Tray and the Trash come after the separator. You can also drag apps, files and links straight onto the dock.") {
                DockItemsEditor(profileID: profileID, section: .items, items: profile.items)
                Divider()
                Text("After the separator").font(.subheadline.weight(.semibold))
                DockItemsEditor(profileID: profileID, section: .others, items: profile.others)
                Divider()
                HStack {
                    DockAddItemMenu(profileID: profileID)
                    Spacer()
                    Button("Replace with macOS Dock Items…") { importFromDock() }
                }
            }

            SettingsGroup(title: "AppSense", footer: "While one of these apps is in front, this profile activates automatically. Switching to an app that isn't linked brings back the profile you picked.") {
                BundleIDList(ids: binding(\.appSense, default: []))
            }

            SettingsGroup(title: "Displays", footer: "Pin this profile to specific displays; other displays follow the active profile.") {
                ForEach(NSScreen.screens, id: \.stableID) { screen in
                    let id = screen.stableID
                    Toggle(screen.localizedName, isOn: Binding(
                        get: { settings.value.displays[id]?.profileID == profileID },
                        set: { on in
                            var c = settings.value.displays[id] ?? DockDisplayConfig()
                            c.profileID = on ? profileID : nil
                            settings.value.displays[id] = c
                        }))
                    .toggleStyle(.checkbox)
                }
            }
        }
    }

    private func importFromDock() {
        let alert = NSAlert()
        alert.messageText = "Replace this profile's items with the macOS Dock's?"
        alert.informativeText = "Your current items in “\(profile?.name ?? "")” are replaced by the apps and folders in the macOS Dock. Widgets and AppSense stay."
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        guard alert.runAboveHUD() == .alertFirstButtonReturn else { return }
        let imported = DockProfileManager.importFromMacDock()
        manager.update(profileID) { p in
            p.items = imported.items
            p.others = imported.others
        }
    }
}

/// Rows for one section of a profile, with reorder / edit / remove.
private struct DockItemsEditor: View {
    let profileID: UUID
    let section: DockSection
    let items: [DockItem]
    private var manager: DockProfileManager { DockProfileManager.shared }

    var body: some View {
        if items.isEmpty {
            Text("Nothing here yet.").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
            DockItemRow(item: item, profileID: profileID,
                        canMoveUp: i > 0, canMoveDown: i < items.count - 1,
                        move: { delta in manager.move(item.id, to: DockLocation(section: section, index: i + delta), in: profileID) },
                        switchSection: {
                            let other: DockSection = section == .items ? .others : .items
                            manager.move(item.id, to: DockLocation(section: other, index: section == .items ? 0 : Int.max), in: profileID)
                        },
                        sectionName: section == .items ? "Move After Separator" : "Move Before Separator")
        }
    }
}

private struct DockItemRow: View {
    let item: DockItem
    let profileID: UUID
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void
    let switchSection: () -> Void
    let sectionName: String
    @State private var editing = false

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayTitle).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if isEditable {
                Button { editing = true } label: { Image(systemName: "pencil") }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $editing, arrowEdge: .trailing) {
                        DockItemEditor(item: item, profileID: profileID).padding(16).frame(width: 340)
                    }
            }
            Menu {
                Button(sectionName, action: switchSection)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
            Button { move(-1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).disabled(!canMoveUp)
            Button { move(1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).disabled(!canMoveDown)
            Button { DockProfileManager.shared.remove(item.id, from: profileID) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Remove from Dock")
        }
    }

    private var isEditable: Bool {
        switch item.kind {
        case .link, .group, .tray, .spacer, .folder: return true
        default: return false
        }
    }

    @ViewBuilder private var icon: some View {
        switch item.kind {
        case .app, .folder, .file:
            if let path = item.appRef?.url?.path ?? item.path { Image(nsImage: DockIcons.file(path)).resizable() }
        case .trash:
            Image(nsImage: NSImage(named: NSImage.trashEmptyName) ?? NSImage()).resizable()
        case .link: Image(systemName: item.symbol ?? "globe").foregroundStyle(.blue)
        case .group: Image(systemName: "square.grid.2x2").foregroundStyle(.secondary)
        case .tray: Image(systemName: "tray.full").foregroundStyle(.blue)
        case .separator: Image(systemName: "line.diagonal").rotationEffect(.degrees(45)).foregroundStyle(.secondary)
        case .spacer: Image(systemName: "arrow.left.and.right").foregroundStyle(.secondary)
        case .flexibleSpacer: Image(systemName: "arrow.left.and.right.square").foregroundStyle(.secondary)
        }
    }

    private var subtitle: String {
        switch item.kind {
        case .app: return item.path ?? item.bundleID ?? ""
        case .folder, .file: return item.path ?? ""
        case .link: return item.url ?? ""
        case .group: return "\(item.apps?.count ?? 0) apps"
        case .tray: return "\(item.files?.count ?? 0) files"
        case .spacer: return String(format: "%.2g× icon width", item.width ?? 0.5)
        case .flexibleSpacer: return "Fills free space in edge-to-edge layout"
        default: return item.kind.displayName
        }
    }
}

/// Edits the details of links, groups, trays, spacers and folders.
private struct DockItemEditor: View {
    let item: DockItem
    let profileID: UUID
    @ObservedObject private var store = DockStores.profiles

    private var current: DockItem { DockProfileManager.shared.profile(profileID)?.item(item.id) ?? item }

    private func binding<T>(_ key: WritableKeyPath<DockItem, T>) -> Binding<T> {
        Binding(get: { current[keyPath: key] }, set: { v in
            DockProfileManager.shared.updateItem(item.id, in: profileID) { $0[keyPath: key] = v }
        })
    }

    private var titleBinding: Binding<String> {
        Binding(get: { current.title ?? "" }, set: { v in
            DockProfileManager.shared.updateItem(item.id, in: profileID) { $0.title = v.isEmpty ? nil : v }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit \(item.kind.displayName)").font(.headline)
            switch item.kind {
            case .link:
                TextField("Title", text: titleBinding)
                TextField("URL", text: Binding(get: { current.url ?? "" }, set: { v in
                    DockProfileManager.shared.updateItem(item.id, in: profileID) { $0.url = v }
                }))
                symbolField
            case .group:
                TextField("Name (optional)", text: titleBinding)
                symbolField
                Text("Apps").font(.subheadline.weight(.semibold))
                ForEach(current.apps ?? [], id: \.self) { ref in
                    HStack {
                        Image(nsImage: DockIcons.app(ref, running: nil)).resizable().frame(width: 18, height: 18)
                        Text(ref.name)
                        Spacer()
                        Button { DockProfileManager.shared.updateItem(item.id, in: profileID) { $0.apps?.removeAll { $0 == ref } } } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.borderless)
                    }
                }
                Button("Add Apps…") {
                    let urls = DockPickers.pick(apps: true)
                    DockProfileManager.shared.updateItem(item.id, in: profileID) { i in
                        var apps = i.apps ?? []
                        for u in urls where !apps.contains(where: { $0.path == u.standardizedFileURL.path }) { apps.append(DockAppRef(url: u)) }
                        i.apps = apps
                    }
                }
            case .tray:
                TextField("Name", text: titleBinding)
                Text("\(current.files?.count ?? 0) files on the tray").foregroundStyle(.secondary)
                Button("Clear Tray") { DockProfileManager.shared.updateItem(item.id, in: profileID) { $0.files = [] } }
                    .disabled((current.files ?? []).isEmpty)
            case .spacer:
                SliderRow(title: "Width", value: Binding(get: { current.width ?? 0.5 }, set: { v in
                    DockProfileManager.shared.updateItem(item.id, in: profileID) { $0.width = v }
                }), range: 0.25...3, step: 0.25, unit: "icons", format: "%.2f")
            case .folder:
                TextField("Label (optional)", text: titleBinding)
            default:
                EmptyView()
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private var symbolField: some View {
        HStack {
            Text("Symbol")
            TextField("SF Symbol name", text: Binding(get: { current.symbol ?? "" }, set: { v in
                DockProfileManager.shared.updateItem(item.id, in: profileID) { $0.symbol = v.isEmpty ? nil : v }
            }))
            Image(systemName: (current.symbol?.isEmpty == false ? current.symbol! : "globe"))
        }
    }
}

private struct DockAddItemMenu: View {
    let profileID: UUID
    @State private var addingLink = false
    @State private var linkURL = ""
    @State private var linkTitle = ""
    private var manager: DockProfileManager { DockProfileManager.shared }

    var body: some View {
        Menu {
            Button("App…") { add(DockPickers.pick(apps: true).map(DockItem.app), section: .items) }
            Button("Folder…") { add(DockPickers.pick(folders: true).map { DockItem(kind: .folder, path: $0.standardizedFileURL.path) }, section: .others) }
            Button("File…") { add(DockPickers.pick().map { DockItem(kind: .file, path: $0.standardizedFileURL.path) }, section: .others) }
            Button("Link…") { addingLink = true }
            Divider()
            Button("App Group") { add([DockItem(kind: .group, symbol: "square.grid.2x2", apps: [])], section: .items) }
            Button("File Tray") { add([.tray], section: .others) }
            Button("Downloads Folder") {
                if let d = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                    add([DockItem(kind: .folder, path: d.path)], section: .others)
                }
            }
            Button("Trash") { add([.trash], section: .others) }
                .disabled(manager.profile(profileID)?.allItems.contains { $0.kind == .trash } ?? false)
            Divider()
            Button("Separator") { add([DockItem(kind: .separator)], section: .items) }
            Button("Spacer") { add([DockItem(kind: .spacer, width: 0.5)], section: .items) }
            Button("Flexible Spacer") { add([DockItem(kind: .flexibleSpacer)], section: .items) }
        } label: {
            Label("Add Item", systemImage: "plus")
        }
        .fixedSize()
        .popover(isPresented: $addingLink) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Add Link").font(.headline)
                TextField("https://example.com", text: $linkURL)
                TextField("Title (optional)", text: $linkTitle)
                HStack {
                    Spacer()
                    Button("Cancel") { addingLink = false }
                    Button("Add") {
                        var s = linkURL.trimmingCharacters(in: .whitespaces)
                        if !s.contains("://") { s = "https://" + s }
                        if let url = URL(string: s) {
                            add([.link(url, title: linkTitle.isEmpty ? nil : linkTitle)], section: .items)
                        }
                        linkURL = ""; linkTitle = ""; addingLink = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(linkURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(16).frame(width: 320)
        }
    }

    private func add(_ items: [DockItem], section: DockSection) {
        guard let p = manager.profile(profileID) else { return }
        let count = section == .items ? p.items.count : p.others.count
        // Keep the Trash last when adding to the trailing section.
        let trashIndex = section == .others ? p.others.firstIndex { $0.kind == .trash } : nil
        for (n, item) in items.enumerated() {
            let index = (trashIndex ?? count) + n
            manager.insert(item, at: DockLocation(section: section, index: item.kind == .trash ? count + n : index), in: profileID)
        }
    }
}

@MainActor
enum DockPickers {
    static func pick(apps: Bool = false, folders: Bool = false) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = folders
        panel.canChooseFiles = !folders
        if apps {
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
        }
        return panel.runAboveHUD() == .OK ? panel.urls : []
    }
}

// MARK: - Widgets pane

struct DockWidgetsPane: View {
    @ObservedObject private var store = DockStores.profiles
    @ObservedObject private var manager = DockProfileManager.shared
    @State private var selectedID: UUID?

    private var profile: DockProfile? {
        store.value.profiles.first { $0.id == selectedID } ?? manager.activeProfile ?? store.value.profiles.first
    }

    var body: some View {
        SettingsPage(title: "Dock Widgets") {
            if let profile {
                SettingsGroup(title: "Profile", footer: "Each profile has its own widget stacks at the start and end of the dock. Several widgets in one stack page with a scroll; click a widget to expand it.") {
                    Picker("Edit widgets for", selection: Binding(get: { profile.id }, set: { selectedID = $0 })) {
                        ForEach(store.value.profiles) { p in Label(p.name, systemImage: p.symbol).tag(p.id) }
                    }
                }
                DockWidgetStackEditor(profileID: profile.id, leading: true, widgets: profile.leadingWidgets)
                DockWidgetStackEditor(profileID: profile.id, leading: false, widgets: profile.trailingWidgets)
                DockWidgetGallery(profileID: profile.id)
            } else {
                Text("Turn on the Hatch Dock to create a profile first.").foregroundStyle(.secondary)
            }
        }
        .onAppear { manager.ensureInitialProfile() }
    }
}

private struct DockWidgetStackEditor: View {
    let profileID: UUID
    let leading: Bool
    let widgets: [DockWidgetInstance]

    private var key: WritableKeyPath<DockProfile, [DockWidgetInstance]> { leading ? \.leadingWidgets : \.trailingWidgets }

    var body: some View {
        SettingsGroup(title: leading ? "Leading stack" : "Trailing stack") {
            if widgets.isEmpty {
                Text("No widgets. Add some from the gallery below.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(widgets.enumerated()), id: \.element.id) { i, w in
                let d = WidgetRegistry.descriptor(w.widgetID)
                HStack(spacing: 10) {
                    Image(systemName: d?.symbol ?? "puzzlepiece.extension").frame(width: 22)
                        .foregroundStyle(d == nil ? Color.secondary : Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d?.name ?? "Missing widget")
                        Text(d?.category ?? w.widgetID).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: Binding(get: { w.size }, set: { s in update { $0[i].size = s } })) {
                        ForEach(d?.supportedSizes ?? WidgetSize.allCases) { s in Text(s.rawValue.capitalized).tag(s) }
                    }
                    .labelsHidden().fixedSize()
                    Button { moveToOtherStack(w) } label: { Image(systemName: leading ? "arrow.right.to.line" : "arrow.left.to.line") }
                        .buttonStyle(.borderless)
                        .help(leading ? "Move to trailing stack" : "Move to leading stack")
                    Button { update { $0.swapAt(i, i - 1) } } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).disabled(i == 0)
                    Button { update { $0.swapAt(i, i + 1) } } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless).disabled(i == widgets.count - 1)
                    Button { update { $0.remove(at: i) } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    private func update(_ change: (inout [DockWidgetInstance]) -> Void) {
        let key = self.key
        DockProfileManager.shared.update(profileID) { change(&$0[keyPath: key]) }
    }

    private func moveToOtherStack(_ w: DockWidgetInstance) {
        DockProfileManager.shared.update(profileID) { p in
            p.leadingWidgets.removeAll { $0.id == w.id }
            p.trailingWidgets.removeAll { $0.id == w.id }
            if leading { p.trailingWidgets.insert(w, at: 0) } else { p.leadingWidgets.append(w) }
        }
    }
}

private struct DockWidgetGallery: View {
    let profileID: UUID

    var body: some View {
        SettingsGroup(title: "Gallery") {
            if WidgetRegistry.all.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("No widgets are installed", systemImage: "puzzlepiece.extension")
                    Text("Widgets come from Hatch's Widgets feature. When it provides widgets they appear here.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(WidgetRegistry.categories, id: \.self) { category in
                Text(category).font(.subheadline.weight(.semibold)).padding(.top, 4)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                    ForEach(WidgetRegistry.all.filter { $0.category == category }) { d in card(d) }
                }
            }
        }
    }

    private func card(_ d: WidgetDescriptor) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: d.symbol).font(.title2).foregroundStyle(Color.accentColor).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(d.name).font(.callout.weight(.semibold))
                    if d.usesNetwork { Image(systemName: "network").font(.caption2).foregroundStyle(.secondary).help("Uses the network") }
                }
                Text(d.summary).font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Menu("Add") {
                    Section("Leading stack") {
                        ForEach(d.supportedSizes) { s in Button("\(s.rawValue.capitalized)") { add(d, s, leading: true) } }
                    }
                    Section("Trailing stack") {
                        ForEach(d.supportedSizes) { s in Button("\(s.rawValue.capitalized)") { add(d, s, leading: false) } }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize().padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(CardBackground(selected: false, cornerRadius: 10))
    }

    private func add(_ d: WidgetDescriptor, _ size: WidgetSize, leading: Bool) {
        let w = DockWidgetInstance(widgetID: d.id, size: size)
        DockProfileManager.shared.update(profileID) { p in
            if leading { p.leadingWidgets.append(w) } else { p.trailingWidgets.append(w) }
        }
    }
}
