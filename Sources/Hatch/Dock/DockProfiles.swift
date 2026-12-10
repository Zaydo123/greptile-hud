import AppKit
import Combine
import SwiftUI

// MARK: - Model

/// An app referenced by a dock item (pinned app or a member of an app group).
struct DockAppRef: Codable, Equatable, Hashable {
    var path: String
    var bundleID: String?

    init(path: String, bundleID: String? = nil) {
        self.path = path
        self.bundleID = bundleID
    }

    init(url: URL) {
        path = url.standardizedFileURL.path
        bundleID = Bundle(url: url)?.bundleIdentifier
    }

    /// Current location of the app (follows the bundle ID if the app moved).
    var url: URL? {
        if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        if let bundleID, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { return u }
        return nil
    }

    var name: String {
        let base = (path as NSString).lastPathComponent
        let fromPath = base.hasSuffix(".app") ? String(base.dropLast(4)) : base
        if let url, let name = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName {
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        return fromPath.isEmpty ? (bundleID ?? "App") : fromPath
    }

    func matches(_ app: NSRunningApplication) -> Bool {
        if let bundleID, let other = app.bundleIdentifier, bundleID == other { return true }
        if let u = app.bundleURL?.standardizedFileURL.path, u == path { return true }
        return false
    }

    func runningApp(in apps: [NSRunningApplication]) -> NSRunningApplication? {
        apps.first(where: matches)
    }
}

/// A file kept on the File Tray shelf. The bookmark lets us follow the file if it's moved.
struct DockFileRef: Codable, Equatable, Hashable, Identifiable {
    var path: String
    var bookmark: Data?
    var id: String { path }

    init(url: URL) {
        path = url.standardizedFileURL.path
        bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        bookmark = try? c.decodeIfPresent(Data.self, forKey: .bookmark)
    }

    /// Resolves the bookmark (if the file moved) and returns its current URL, or nil if it's gone.
    func resolved() -> URL? {
        if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        if let bookmark {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
               FileManager.default.fileExists(atPath: u.path) {
                return u
            }
        }
        return nil
    }
}

struct DockItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case app, folder, file, link, separator, spacer, flexibleSpacer, group, tray, trash

        var displayName: String {
            switch self {
            case .app: return "App"
            case .folder: return "Folder"
            case .file: return "File"
            case .link: return "Link"
            case .separator: return "Separator"
            case .spacer: return "Spacer"
            case .flexibleSpacer: return "Flexible spacer"
            case .group: return "App group"
            case .tray: return "File Tray"
            case .trash: return "Trash"
            }
        }
    }

    var id = UUID()
    var kind: Kind
    /// App / folder / file location.
    var path: String?
    var bundleID: String?
    /// Link target.
    var url: String?
    /// Custom title (links, groups, trays, folders).
    var title: String?
    /// SF Symbol (links, groups).
    var symbol: String?
    /// Spacer width in icon sizes.
    var width: Double?
    /// App group members.
    var apps: [DockAppRef]?
    /// File Tray contents.
    var files: [DockFileRef]?

    init(kind: Kind, path: String? = nil, bundleID: String? = nil, url: String? = nil, title: String? = nil,
         symbol: String? = nil, width: Double? = nil, apps: [DockAppRef]? = nil, files: [DockFileRef]? = nil) {
        self.kind = kind; self.path = path; self.bundleID = bundleID; self.url = url; self.title = title
        self.symbol = symbol; self.width = width; self.apps = apps; self.files = files
    }

    /// Tolerant decoding: unknown kinds become spacers, missing fields fall back to defaults,
    /// so a profile file written by a newer/older Hatch never wipes the user's dock.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        kind = ((try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil).flatMap(Kind.init(rawValue:)) ?? .spacer
        path = try? c.decodeIfPresent(String.self, forKey: .path)
        bundleID = try? c.decodeIfPresent(String.self, forKey: .bundleID)
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        symbol = try? c.decodeIfPresent(String.self, forKey: .symbol)
        width = try? c.decodeIfPresent(Double.self, forKey: .width)
        apps = try? c.decodeIfPresent([DockAppRef].self, forKey: .apps)
        files = try? c.decodeIfPresent([DockFileRef].self, forKey: .files)
    }

    static func app(_ url: URL) -> DockItem {
        let ref = DockAppRef(url: url)
        return DockItem(kind: .app, path: ref.path, bundleID: ref.bundleID)
    }

    static func fileOrFolder(_ url: URL) -> DockItem {
        if url.pathExtension == "app" { return .app(url) }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return DockItem(kind: isDir.boolValue ? .folder : .file, path: url.standardizedFileURL.path)
    }

    static func link(_ url: URL, title: String? = nil) -> DockItem {
        DockItem(kind: .link, url: url.absoluteString, title: title ?? url.host ?? url.absoluteString, symbol: "globe")
    }

    static var trash: DockItem { DockItem(kind: .trash) }
    static var tray: DockItem { DockItem(kind: .tray, title: "File Tray", files: []) }

    var appRef: DockAppRef? {
        guard kind == .app, let path else { return nil }
        return DockAppRef(path: path, bundleID: bundleID)
    }

    var fileURL: URL? { path.map { URL(fileURLWithPath: $0) } }

    var linkURL: URL? { url.flatMap(URL.init(string:)) }

    /// Things this item stands for that shouldn't also appear as separate running apps.
    var representedApps: [DockAppRef] {
        switch kind {
        case .app: return appRef.map { [$0] } ?? []
        case .group: return apps ?? []
        default: return []
        }
    }

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        switch kind {
        case .app: return appRef?.name ?? "App"
        case .folder, .file:
            guard let path else { return kind.displayName }
            return FileManager.default.displayName(atPath: path)
        case .link: return linkURL?.host ?? url ?? "Link"
        case .group: return "Group"
        case .tray: return "File Tray"
        case .trash: return "Trash"
        default: return kind.displayName
        }
    }
}

struct DockWidgetInstance: Codable, Identifiable, Equatable {
    var id = UUID()
    var widgetID: String
    var size: WidgetSize = .small

    init(widgetID: String, size: WidgetSize) {
        self.widgetID = widgetID
        self.size = size
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        widgetID = ((try? c.decodeIfPresent(String.self, forKey: .widgetID)) ?? nil) ?? ""
        size = ((try? c.decodeIfPresent(String.self, forKey: .size)) ?? nil).flatMap(WidgetSize.init(rawValue:)) ?? .small
    }
}

struct DockProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var symbol: String = "square.grid.2x2"
    /// Main section (apps, groups, links…). Running apps follow these.
    var items: [DockItem] = []
    /// Trailing section after the separator (folders, File Tray, Trash…).
    var others: [DockItem] = []
    var leadingWidgets: [DockWidgetInstance] = []
    var trailingWidgets: [DockWidgetInstance] = []
    /// AppSense: bundle IDs that activate this profile while frontmost.
    var appSense: [String] = []
    var shortcut: KeyCombo? = nil

    init(name: String, symbol: String = "square.grid.2x2", items: [DockItem] = [], others: [DockItem] = []) {
        self.name = name; self.symbol = symbol; self.items = items; self.others = others
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? "Profile"
        symbol = ((try? c.decodeIfPresent(String.self, forKey: .symbol)) ?? nil) ?? "square.grid.2x2"
        items = ((try? c.decodeIfPresent([DockItem].self, forKey: .items)) ?? nil) ?? []
        others = ((try? c.decodeIfPresent([DockItem].self, forKey: .others)) ?? nil) ?? []
        leadingWidgets = ((try? c.decodeIfPresent([DockWidgetInstance].self, forKey: .leadingWidgets)) ?? nil) ?? []
        trailingWidgets = ((try? c.decodeIfPresent([DockWidgetInstance].self, forKey: .trailingWidgets)) ?? nil) ?? []
        appSense = ((try? c.decodeIfPresent([String].self, forKey: .appSense)) ?? nil) ?? []
        shortcut = try? c.decodeIfPresent(KeyCombo.self, forKey: .shortcut)
    }

    var allItems: [DockItem] { items + others }

    func item(_ id: UUID) -> DockItem? { allItems.first { $0.id == id } }
}

struct DockProfilesState: Codable, Equatable {
    var profiles: [DockProfile] = []
    /// The profile picked by the user (AppSense may temporarily show another).
    var activeProfileID: UUID? = nil
    var didInitialImport = false
}

enum DockSection: Equatable { case items, others }

/// Where something sits / should be inserted in a profile.
struct DockLocation: Equatable {
    var section: DockSection
    var index: Int
}

// MARK: - Manager

/// Owns profile state: activation (manual, AppSense, per-display, shortcuts), editing helpers,
/// and importing from the macOS Dock.
@MainActor
final class DockProfileManager: ObservableObject {
    static let shared = DockProfileManager()

    let store = DockStores.profiles
    /// The profile currently shown on displays that follow the active profile.
    @Published private(set) var activeProfileID: UUID?
    private var appSense = DockAppSense()
    private var cancellables: Set<AnyCancellable> = []
    private var activationToken: NSObjectProtocol?
    private var shortcutHandler: UUID?

    private init() {}

    var profiles: [DockProfile] { store.value.profiles }

    var activeProfile: DockProfile? {
        profiles.first { $0.id == activeProfileID } ?? profiles.first
    }

    func profile(_ id: UUID?) -> DockProfile? {
        guard let id else { return nil }
        return profiles.first { $0.id == id }
    }

    /// The profile a display shows: its explicit assignment, else the active profile.
    func profile(forDisplay screenID: String) -> DockProfile? {
        if let assigned = DockStores.settings.value.displays[screenID]?.profileID, let p = profile(assigned) { return p }
        return activeProfile
    }

    // MARK: Lifecycle

    func start() {
        ensureInitialProfile()
        appSense = DockAppSense(manualProfile: (store.value.activeProfileID ?? profiles.first?.id)?.uuidString)
        refreshActive()
        if let front = NSWorkspace.shared.frontmostApplication { frontmostChanged(front) }

        activationToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.frontmostChanged(app) }
        }
        store.$value.map(\.profiles).removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshActive() }
        }.store(in: &cancellables)

        shortcutHandler = InputTap.shared.addHandler(priority: 40) { [weak self] type, event in
            guard type == .keyDown, let self, !event.isAutorepeat else { return false }
            let flags = event.modifierFlags.shortcutRelevant
            guard !flags.isEmpty else { return false }
            let code = event.keyCode
            guard let match = self.profiles.first(where: { $0.shortcut?.matches(keyCode: code, flags: flags) == true })
            else { return false }
            self.activate(match.id)
            return true
        }
    }

    func stop() {
        if let activationToken { NSWorkspace.shared.notificationCenter.removeObserver(activationToken) }
        activationToken = nil
        if let shortcutHandler { InputTap.shared.removeHandler(shortcutHandler) }
        shortcutHandler = nil
        cancellables.removeAll()
    }

    /// User picks a profile explicitly.
    func activate(_ id: UUID) {
        guard profile(id) != nil else { return }
        appSense.choose(id.uuidString)
        store.value.activeProfileID = id
        refreshActive()
    }

    private func frontmostChanged(_ app: NSRunningApplication) {
        guard app.processIdentifier != getpid() else { return }
        let links = profiles.filter { !$0.appSense.isEmpty }.map { (profile: $0.id.uuidString, bundleIDs: $0.appSense) }
        if appSense.frontmostChanged(to: app.bundleIdentifier, links: links) { refreshActive() }
    }

    private func refreshActive() {
        if appSense.manualProfile == nil || profile(appSense.manualProfile.flatMap(UUID.init(uuidString:))) == nil {
            appSense.manualProfile = (store.value.activeProfileID.flatMap { profile($0)?.id } ?? profiles.first?.id)?.uuidString
        }
        if let s = appSense.senseProfile, profile(UUID(uuidString: s)) == nil { appSense.senseProfile = nil }
        let id = appSense.activeProfile.flatMap(UUID.init(uuidString:))
        if id != activeProfileID { activeProfileID = id }
    }

    // MARK: Editing

    func update(_ id: UUID, _ change: (inout DockProfile) -> Void) {
        guard let i = store.value.profiles.firstIndex(where: { $0.id == id }) else { return }
        var p = store.value.profiles[i]
        change(&p)
        if p != store.value.profiles[i] { store.value.profiles[i] = p }
    }

    @discardableResult
    func addProfile(name: String, symbol: String = "square.grid.2x2", importFromDock: Bool = false) -> UUID {
        var p = DockProfile(name: uniqueName(name), symbol: symbol)
        if importFromDock {
            let imported = Self.importFromMacDock()
            p.items = imported.items
            p.others = imported.others
        } else {
            p.items = [.app(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))]
            p.others = [.trash]
        }
        store.value.profiles.append(p)
        return p.id
    }

    @discardableResult
    func duplicate(_ id: UUID) -> UUID? {
        guard let src = profile(id) else { return nil }
        var copy = src
        copy.id = UUID()
        copy.name = uniqueName(src.name + " Copy")
        copy.shortcut = nil
        copy.appSense = []
        copy.items = src.items.map { var i = $0; i.id = UUID(); return i }
        copy.others = src.others.map { var i = $0; i.id = UUID(); return i }
        copy.leadingWidgets = src.leadingWidgets.map { var w = $0; w.id = UUID(); return w }
        copy.trailingWidgets = src.trailingWidgets.map { var w = $0; w.id = UUID(); return w }
        let at = (store.value.profiles.firstIndex { $0.id == id } ?? store.value.profiles.count - 1) + 1
        store.value.profiles.insert(copy, at: at)
        return copy.id
    }

    func delete(_ id: UUID) {
        guard profiles.count > 1 else { return }
        store.value.profiles.removeAll { $0.id == id }
        if store.value.activeProfileID == id { store.value.activeProfileID = profiles.first?.id }
        for (key, var cfg) in DockStores.settings.value.displays where cfg.profileID == id {
            cfg.profileID = nil
            DockStores.settings.value.displays[key] = cfg
        }
        refreshActive()
    }

    func moveProfiles(from source: IndexSet, to destination: Int) {
        store.value.profiles.move(fromOffsets: source, toOffset: destination)
    }

    private func uniqueName(_ base: String) -> String {
        let names = Set(profiles.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Inserts an item at a location (clamped), removing any other copy of the same app.
    func insert(_ item: DockItem, at location: DockLocation, in profileID: UUID) {
        update(profileID) { p in
            if let ref = item.appRef {
                p.items.removeAll { $0.appRef.map { $0.path == ref.path || ($0.bundleID != nil && $0.bundleID == ref.bundleID) } ?? false }
                p.others.removeAll { $0.appRef.map { $0.path == ref.path } ?? false }
            }
            switch location.section {
            case .items: p.items.insert(item, at: min(max(0, location.index), p.items.count))
            case .others: p.others.insert(item, at: min(max(0, location.index), p.others.count))
            }
        }
    }

    /// Moves an existing item to a location expressed in the list *without* that item.
    func move(_ itemID: UUID, to location: DockLocation, in profileID: UUID) {
        update(profileID) { p in
            guard let item = p.items.first(where: { $0.id == itemID }) ?? p.others.first(where: { $0.id == itemID }) else { return }
            p.items.removeAll { $0.id == itemID }
            p.others.removeAll { $0.id == itemID }
            switch location.section {
            case .items: p.items.insert(item, at: min(max(0, location.index), p.items.count))
            case .others: p.others.insert(item, at: min(max(0, location.index), p.others.count))
            }
        }
    }

    func remove(_ itemID: UUID, from profileID: UUID) {
        update(profileID) { p in
            p.items.removeAll { $0.id == itemID }
            p.others.removeAll { $0.id == itemID }
        }
    }

    func updateItem(_ itemID: UUID, in profileID: UUID, _ change: (inout DockItem) -> Void) {
        update(profileID) { p in
            if let i = p.items.firstIndex(where: { $0.id == itemID }) { change(&p.items[i]) }
            if let i = p.others.firstIndex(where: { $0.id == itemID }) { change(&p.others[i]) }
        }
    }

    // MARK: Import

    /// Creates the "Default" profile from the macOS Dock on first run.
    func ensureInitialProfile() {
        guard store.value.profiles.isEmpty else { return }
        let imported = Self.importFromMacDock()
        var p = DockProfile(name: "Default", symbol: "house")
        p.items = imported.items
        p.others = imported.others
        store.value.profiles = [p]
        store.value.activeProfileID = p.id
        store.value.didInitialImport = true
        store.saveNow()
    }

    /// Reads `persistent-apps` / `persistent-others` from the macOS Dock preferences.
    static func importFromMacDock() -> (items: [DockItem], others: [DockItem]) {
        let prefs = UserDefaults(suiteName: "com.apple.dock")?.dictionaryRepresentation() ?? [:]
        let parsed = DockPlist.parse(prefs)
        var items: [DockItem] = [.app(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))]
        items += parsed.apps.compactMap(convert)
        var others = parsed.others.compactMap(convert)
        if !others.contains(where: { $0.kind == .trash }) { others.append(.trash) }
        // Drop duplicates (e.g. Finder pinned explicitly).
        var seen = Set<String>()
        items = items.filter { item in
            guard let path = item.path, item.kind == .app else { return true }
            return seen.insert(path).inserted
        }
        return (items, others)
    }

    private static func convert(_ i: ImportedDockItem) -> DockItem? {
        switch i.kind {
        case .app:
            guard let url = i.url, url.isFileURL else {
                if let id = i.bundleIdentifier, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return .app(u) }
                return nil
            }
            var item = DockItem.app(url)
            if item.bundleID == nil { item.bundleID = i.bundleIdentifier }
            return item
        case .folder:
            guard let url = i.url, url.isFileURL else { return nil }
            return DockItem(kind: .folder, path: url.standardizedFileURL.path, title: i.label.isEmpty ? nil : i.label)
        case .file:
            guard let url = i.url, url.isFileURL else { return nil }
            return DockItem(kind: .file, path: url.standardizedFileURL.path)
        case .url:
            guard let url = i.url else { return nil }
            return .link(url, title: i.label.isEmpty ? nil : i.label)
        case .spacer: return DockItem(kind: .spacer, width: 1)
        case .smallSpacer: return DockItem(kind: .spacer, width: 0.5)
        case .flexSpacer: return DockItem(kind: .flexibleSpacer)
        }
    }
}
