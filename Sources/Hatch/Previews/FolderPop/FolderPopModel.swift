import AppKit
import Combine
import SwiftUI

/// A file or folder listed in Folder Pop.
struct FolderPopItem: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    /// A real folder you can navigate into (not a package such as an .app).
    let isFolder: Bool
    let kind: String
    let modified: Date?
    let added: Date?
    let size: Int64?
    let isHidden: Bool
    var id: URL { url }
}

/// Fixed metrics shared by the Folder Pop view and its size calculation.
enum FolderPopMetrics {
    static let padding: CGFloat = 14
    static let headerHeight: CGFloat = 46
    static let toolbarHeight: CGFloat = 36
    static let gap: CGFloat = 10
    static let rowHeight: CGFloat = 50
    static let rowSpacing: CGFloat = 6
    static let gridCellHeight: CGFloat = 96
    static let gridMinCellWidth: CGFloat = 84
    static let gridSpacing: CGFloat = 8
    static let emptyHeight: CGFloat = 120
    static let minHeight: CGFloat = 220

    static func gridColumns(width: CGFloat) -> Int {
        max(3, Int((width - padding * 2 + gridSpacing) / (gridMinCellWidth + gridSpacing)))
    }
}

/// Loads, sorts and watches one folder for the Folder Pop panel; supports navigating into
/// sub-folders with a back stack.
@MainActor
final class FolderPopModel: ObservableObject {
    let rootURL: URL
    @Published private(set) var stack: [URL] = []
    @Published private(set) var items: [FolderPopItem] = []
    @Published private(set) var totalCount = 0
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var displayLimit: Int
    @Published private(set) var panelSize = CGSize(width: 360, height: 300)
    @Published var prefs: FolderPopPrefs {
        didSet {
            guard prefs != oldValue else { return }
            if !applyingStoredPrefs { persistPrefs() }
            if prefs.showHidden != oldValue.showHidden { reload() } else { resort() }
            updateSize()
        }
    }

    /// Largest visible size the panel may take (set by the controller from the screen).
    var availableSize = CGSize(width: 800, height: 700) { didSet { updateSize() } }
    var onDismiss: (() -> Void)?

    private var rawItems: [FolderPopItem] = []
    private var applyingStoredPrefs = false
    private var loadToken = 0
    private var watcher: DispatchSourceFileSystemObject?
    private var reloadWork: DispatchWorkItem?
    private var settings: FolderPopSettings { PreviewStores.folderPop.value }

    var currentURL: URL { stack.last ?? rootURL }
    var hasMore: Bool { totalCount > displayLimit }
    var title: String { FileManager.default.displayName(atPath: currentURL.path) }

    init(root: URL) {
        rootURL = root.standardizedFileURL
        let s = PreviewStores.folderPop.value
        prefs = s.prefs(for: root.standardizedFileURL)
        displayLimit = max(20, s.pageSize)
        updateSize()
    }

    // MARK: Lifecycle

    /// Called each time the panel shows this folder: back to the root, fresh listing, live updates on.
    func activate(completion: (() -> Void)?) {
        if !stack.isEmpty { stack = [] }
        applyStoredPrefs(settings.prefs(for: rootURL))
        displayLimit = max(20, settings.pageSize)
        reload(completion: completion)
        startWatching()
    }

    func deactivate() {
        stopWatching()
        reloadWork?.cancel()
        reloadWork = nil
        loadToken += 1  // a listing still in flight is dropped, not published
        isLoading = false
    }

    func settingsChanged() {
        applyStoredPrefs(settings.prefs(for: currentURL))
        resort()
        updateSize()
    }

    // MARK: Navigation

    func open(_ item: FolderPopItem) {
        if item.isFolder && settings.navigateIntoFolders {
            navigate(to: item.url)
        } else {
            NSWorkspace.shared.open(item.url)
            if settings.closeAfterOpening { onDismiss?() }
        }
    }

    func navigate(to url: URL) {
        stack.append(url.standardizedFileURL)
        enterCurrent()
    }

    func goBack() {
        guard !stack.isEmpty else { return }
        stack.removeLast()
        enterCurrent()
    }

    /// Jump to a breadcrumb level: -1 = root, otherwise index into `stack`.
    func goTo(level: Int) {
        let keep = max(0, level + 1)
        guard keep < stack.count else { return }
        stack = Array(stack.prefix(keep))
        enterCurrent()
    }

    func openInFinder() {
        NSWorkspace.shared.open(currentURL)
        onDismiss?()
    }

    func reveal(_ item: FolderPopItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
        onDismiss?()
    }

    func copyPath(_ item: FolderPopItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item.url as NSURL])
        NSPasteboard.general.setString(item.url.path, forType: .string)
    }

    func moveToTrash(_ item: FolderPopItem) {
        NSWorkspace.shared.recycle([item.url]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.reload() }
        }
    }

    func showMore() {
        displayLimit += max(20, settings.pageSize)
        resort()
        updateSize()
    }

    private func enterCurrent() {
        applyStoredPrefs(settings.prefs(for: currentURL))
        displayLimit = max(20, settings.pageSize)
        items = []
        totalCount = 0
        reload()
        startWatching()
    }

    // MARK: Loading

    func reload(completion: (() -> Void)? = nil) {
        loadToken += 1
        let token = loadToken
        let url = currentURL
        let showHidden = prefs.showHidden
        if items.isEmpty { isLoading = true }
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                FolderPopLoader.list(url, showHidden: showHidden)
            }.value
            guard let self, token == self.loadToken else { return }
            self.isLoading = false
            switch result {
            case .success(let list):
                self.errorMessage = nil
                self.rawItems = list
            case .failure(let message):
                self.errorMessage = message
                self.rawItems = []
            }
            self.resort()
            self.updateSize()
            completion?()
        }
    }

    private func resort() {
        let sorted = FolderPopLoader.sort(rawItems, prefs: prefs, foldersFirst: settings.foldersFirst)
        totalCount = sorted.count
        let visible = Array(sorted.prefix(displayLimit))
        if visible != items { items = visible }
    }

    /// Switches to saved preferences without writing them back.
    private func applyStoredPrefs(_ stored: FolderPopPrefs) {
        guard stored != prefs else { return }
        applyingStoredPrefs = true
        prefs = stored
        applyingStoredPrefs = false
    }

    private func persistPrefs() {
        let store = PreviewStores.folderPop
        if store.value.rememberPerFolder {
            store.value.perFolder[currentURL.path] = prefs
        } else {
            store.value.defaults = prefs
        }
    }

    // MARK: Live updates

    private func startWatching() {
        stopWatching()
        let fd = Darwin.open(currentURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        watcher = source
    }

    private func stopWatching() {
        watcher?.cancel()
        watcher = nil
    }

    private func scheduleReload() {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.reload() } }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    // MARK: Size

    private func updateSize() {
        let m = FolderPopMetrics.self
        let width = min(CGFloat(max(280, settings.width)), availableSize.width)
        let rows: Int
        let contentHeight: CGFloat
        let count = items.count + (hasMore ? 1 : 0)
        if prefs.viewMode == .grid {
            let cols = m.gridColumns(width: width)
            rows = Int((Double(items.count) / Double(cols)).rounded(.up))
            contentHeight = (rows == 0 ? 0 : CGFloat(rows) * m.gridCellHeight + CGFloat(rows - 1) * m.gridSpacing + 8)
                + (hasMore ? m.rowHeight + m.gridSpacing : 0)
        } else {
            rows = count
            contentHeight = rows == 0 ? 0 : CGFloat(rows) * m.rowHeight + CGFloat(rows - 1) * m.rowSpacing + 8
        }
        let chrome = m.padding * 2 + m.headerHeight + m.gap + m.toolbarHeight + m.gap
        let content = (items.isEmpty ? m.emptyHeight : contentHeight)
        let maxHeight = min(CGFloat(settings.maxHeight), availableSize.height)
        let height = min(max(chrome + content, m.minHeight), maxHeight)
        let size = CGSize(width: width.rounded(), height: height.rounded())
        if size != panelSize { panelSize = size }
    }
}

/// File-system work, run off the main thread.
enum FolderPopLoader {
    enum Result: Sendable {
        case success([FolderPopItem])
        case failure(String)
    }

    static let keys: [URLResourceKey] = [
        .localizedNameKey, .isDirectoryKey, .isPackageKey, .contentModificationDateKey, .addedToDirectoryDateKey,
        .fileSizeKey, .localizedTypeDescriptionKey, .isHiddenKey, .isAliasFileKey, .isSymbolicLinkKey,
    ]

    static func list(_ url: URL, showHidden: Bool) -> Result {
        let fm = FileManager.default
        let urls: [URL]
        do {
            urls = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                              options: showHidden ? [] : [.skipsHiddenFiles])
        } catch {
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError {
                return .failure("Hatch doesn’t have permission to read this folder.")
            }
            return .failure(ns.localizedDescription)
        }
        let set = Set(keys)
        let items: [FolderPopItem] = urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: set) else { return nil }
            var isFolder = (v.isDirectory ?? false) && !(v.isPackage ?? false)
            if !isFolder, v.isAliasFile == true || v.isSymbolicLink == true,
               let target = try? URL(resolvingAliasFileAt: u),
               let tv = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) {
                isFolder = (tv.isDirectory ?? false) && !(tv.isPackage ?? false)
            }
            return FolderPopItem(url: u, name: v.localizedName ?? u.lastPathComponent, isFolder: isFolder,
                                 kind: v.localizedTypeDescription ?? (isFolder ? "Folder" : "Document"),
                                 modified: v.contentModificationDate, added: v.addedToDirectoryDate,
                                 size: v.fileSize.map(Int64.init), isHidden: v.isHidden ?? false)
        }
        return .success(items)
    }

    static func sort(_ items: [FolderPopItem], prefs: FolderPopPrefs, foldersFirst: Bool) -> [FolderPopItem] {
        func cmp<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
            switch (a, b) {
            case let (x?, y?): return x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame)
            case (nil, nil): return .orderedSame
            // Missing values (e.g. folder sizes) always go last.
            case (nil, _): return prefs.ascending ? .orderedDescending : .orderedAscending
            case (_, nil): return prefs.ascending ? .orderedAscending : .orderedDescending
            }
        }
        return items.sorted { a, b in
            if foldersFirst && a.isFolder != b.isFolder { return a.isFolder }
            let r: ComparisonResult
            switch prefs.sort {
            case .name: r = a.name.localizedStandardCompare(b.name)
            case .dateModified: r = cmp(a.modified, b.modified)
            case .dateAdded: r = cmp(a.added ?? a.modified, b.added ?? b.modified)
            case .size: r = cmp(a.size, b.size)
            case .kind: r = a.kind.localizedStandardCompare(b.kind)
            }
            if r == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return prefs.ascending ? r == .orderedAscending : r == .orderedDescending
        }
    }
}
