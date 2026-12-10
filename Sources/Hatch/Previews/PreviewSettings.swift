import AppKit
import SwiftUI

// MARK: - Dock preview settings

enum PreviewLayoutMode: String, Codable, CaseIterable, Identifiable {
    case thumbnails, compactList, largePreviews
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .thumbnails: return "Thumbnails"
        case .compactList: return "Compact List"
        case .largePreviews: return "Large Previews"
        }
    }
}

enum PreviewTitleStyle: String, Codable, CaseIterable, Identifiable {
    /// Title pill + buttons in a row above the window image.
    case above
    /// Title pill + buttons overlaid on top of the window image.
    case embedded
    /// No title; buttons (if any) are overlaid on the image.
    case hidden
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .above: return "Above"
        case .embedded: return "Embedded"
        case .hidden: return "Hidden"
        }
    }
}

enum PreviewButtonPlacement: String, Codable, CaseIterable, Identifiable {
    case trailing, leading
    var id: String { rawValue }
    var displayName: String { self == .trailing ? "Right" : "Left" }
}

enum PreviewButtonVisibility: String, Codable, CaseIterable, Identifiable {
    case always, onHover, never
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .always: return "Always"
        case .onHover: return "On Hover"
        case .never: return "Never"
        }
    }
}

enum PreviewZoomAction: String, Codable, CaseIterable, Identifiable {
    case zoom, fullScreen
    var id: String { rawValue }
    var displayName: String { self == .zoom ? "Zoom (fill screen)" : "Full Screen" }
}

struct PreviewSettings: Codable, Equatable {
    // Behaviour
    var enabled = true
    var hoverDelay: Double = 0.12
    var hideDelay: Double = 0.25
    var showEmptyState = true
    var includeMinimized = true
    var includeHiddenApps = true

    // Layout
    var layout: PreviewLayoutMode = .thumbnails
    var maxColumns: Int = 4
    var autoCompact = true
    var autoCompactThreshold: Int = 8
    var titleStyle: PreviewTitleStyle = .above
    var showWindowCount = true

    // Size
    var previewWidth: Double = 280
    var previewHeight: Double = 175
    var lockAspectRatio = true
    var dynamicSizing = false

    // Buttons
    var buttonPlacement: PreviewButtonPlacement = .trailing
    var buttonVisibility: PreviewButtonVisibility = .always
    var showCloseButton = true
    var showMinimizeButton = true
    var showZoomButton = true
    var zoomAction: PreviewZoomAction = .zoom
    var headerMinimizeAll = true
    var headerCloseAll = false
    var headerQuit = true
    var middleClickCloses = true

    // Thumbnails
    var showBadges = true
    var liveRefresh = true
    var refreshInterval: Double = 1.0

    // Expand on hover
    var expandOnHover = true
    var expandDelay: Double = 1.2

    // Gestures
    var swipeToMinimize = true
    var swipeToFill = true
    var swipeToTile = true
    var shakeToFocus = true

    /// Preview height honouring the 16:10 lock.
    var effectiveHeight: Double { lockAspectRatio ? (previewWidth * 10 / 16).rounded() : previewHeight }

    var anySwipeEnabled: Bool { swipeToMinimize || swipeToFill || swipeToTile }
    var anyCardButton: Bool { buttonVisibility != .never && (showCloseButton || showMinimizeButton || showZoomButton) }
}

// MARK: - Folder Pop settings

enum FolderPopViewMode: String, Codable, CaseIterable, Identifiable {
    case list, grid
    var id: String { rawValue }
    var displayName: String { self == .list ? "List" : "Grid" }
    var symbol: String { self == .list ? "list.bullet" : "square.grid.2x2" }
}

enum FolderPopSort: String, Codable, CaseIterable, Identifiable {
    case name, dateModified, dateAdded, size, kind
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .name: return "Name"
        case .dateModified: return "Date Modified"
        case .dateAdded: return "Date Added"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
    var symbol: String {
        switch self {
        case .name: return "textformat"
        case .dateModified: return "calendar"
        case .dateAdded: return "calendar.badge.plus"
        case .size: return "internaldrive"
        case .kind: return "doc.on.doc"
        }
    }
}

/// View options for one folder (or the global defaults).
struct FolderPopPrefs: Codable, Equatable {
    var sort: FolderPopSort = .dateModified
    var ascending = false
    var showHidden = false
    var viewMode: FolderPopViewMode = .list

    init(sort: FolderPopSort = .dateModified, ascending: Bool = false, showHidden: Bool = false, viewMode: FolderPopViewMode = .list) {
        self.sort = sort
        self.ascending = ascending
        self.showHidden = showHidden
        self.viewMode = viewMode
    }

    // Tolerant decoding: entries in the per-folder dictionary may predate newly added keys.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sort = (try? c.decodeIfPresent(FolderPopSort.self, forKey: .sort)) ?? .dateModified
        ascending = (try? c.decodeIfPresent(Bool.self, forKey: .ascending)) ?? false
        showHidden = (try? c.decodeIfPresent(Bool.self, forKey: .showHidden)) ?? false
        viewMode = (try? c.decodeIfPresent(FolderPopViewMode.self, forKey: .viewMode)) ?? .list
    }
}

struct FolderPopSettings: Codable, Equatable {
    var enabled = true
    var defaults = FolderPopPrefs()
    /// Remember sort / hidden-files / view mode separately for each folder.
    var rememberPerFolder = true
    var perFolder: [String: FolderPopPrefs] = [:]
    var foldersFirst = false
    var navigateIntoFolders = true
    var closeAfterOpening = true
    var width: Double = 360
    var maxHeight: Double = 520
    /// Items shown before a "Show more" row (big folders load lazily).
    var pageSize: Int = 150

    func prefs(for url: URL) -> FolderPopPrefs {
        guard rememberPerFolder else { return defaults }
        return perFolder[url.standardizedFileURL.path] ?? defaults
    }
}

// MARK: - Media settings

enum MediaPlacement: String, Codable, CaseIterable, Identifiable {
    case above, below, replace
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .above: return "Above Windows"
        case .below: return "Below Windows"
        case .replace: return "Instead of Windows"
        }
    }
}

struct MediaSettings: Codable, Equatable {
    var enabled = true
    var placement: MediaPlacement = .above
    var showArtwork = true
    var scrollChangesVolume = true
    /// Fetches synced lyrics from lrclib.net. Online, so off by default.
    var lyricsEnabled = false
    /// Downloads Spotify cover art from Spotify's CDN. Online, so off by default.
    var onlineArtwork = false
    /// Bundle ID of the player popped out to the desktop, if any.
    var pinnedBundleID: String? = nil
    var pinnedOrigin: [Double]? = nil
}

// MARK: - Stores

@MainActor
enum PreviewStores {
    static let previews = PersistedStore(name: "dock-previews", default: PreviewSettings())
    static let folderPop = PersistedStore(name: "folder-pop", default: FolderPopSettings())
    static let media = PersistedStore(name: "media-controls", default: MediaSettings())
}
