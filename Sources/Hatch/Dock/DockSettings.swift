import AppKit
import SwiftUI

/// Everything about how the Hatch Dock looks and behaves (profiles live in `DockProfilesState`).
struct DockSettings: Codable, Equatable {
    enum LayoutStyle: String, Codable, CaseIterable, Identifiable {
        case floating, edgeToEdge
        var id: String { rawValue }
        var displayName: String { self == .floating ? "Floating" : "Edge to edge" }
    }

    enum DisplayMode: String, Codable, CaseIterable, Identifiable {
        case mainOnly, allDisplays
        var id: String { rawValue }
        var displayName: String { self == .mainOnly ? "Main display only" : "All displays" }
    }

    enum AutoHide: String, Codable, CaseIterable, Identifiable {
        case off, always, whenOverlapped
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .off: return "Off"
            case .always: return "Always"
            case .whenOverlapped: return "When a window overlaps"
            }
        }
    }

    enum Indicator: String, Codable, CaseIterable, Identifiable {
        case dot, card, none
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .dot: return "Dot"
            case .card: return "Tinted card"
            case .none: return "None"
            }
        }
    }

    enum FrontmostClick: String, Codable, CaseIterable, Identifiable {
        case nothing, minimize, hide
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .nothing: return "Do nothing"
            case .minimize: return "Minimize its windows"
            case .hide: return "Hide the app"
            }
        }
    }

    var enabled = false
    var hideNativeDock = false
    /// We offer to hide the macOS Dock once, the first time the Hatch Dock is turned on.
    var askedAboutNativeDock = false

    // Placement
    var layout: LayoutStyle = .floating
    var edge: ScreenEdge = .bottom
    var displayMode: DisplayMode = .mainOnly
    /// Per-display overrides keyed by `NSScreen.stableID`.
    var displays: [String: DockDisplayConfig] = [:]

    // Size
    var iconSize: Double = 54
    var spacing: Double = 6
    var padding: Double = 9
    /// Gap between a floating dock and the screen edge.
    var edgeInset: Double = 6

    // Magnification
    var magnification: DockMagnificationMode = .normal
    var magnifiedSize: Double = 96
    /// How far the magnification spreads, in icons on each side.
    var waveReach: Double = 2.6

    // Auto-hide
    var autoHide: AutoHide = .off
    var revealDelay: Double = 0.2
    var hideInFullScreen = true

    // Items & indicators
    var indicator: Indicator = .dot
    var showLabels = true
    var showSeparators = true
    var showRunningApps = true
    var showBadges = true
    var bounceOnLaunch = true
    var showProfileButton = true
    var frontmostClick: FrontmostClick = .nothing
    var hoverPreviews = true
    var hoverFolders = true

    /// Apps the user added to Login Items from the dock's context menu (local record only).
    var loginItemPaths: [String] = []
}

struct DockDisplayConfig: Codable, Equatable {
    var enabled: Bool = true
    /// nil = use the global edge.
    var edge: ScreenEdge? = nil
    /// nil = follow the active profile.
    var profileID: UUID? = nil

    init(enabled: Bool = true, edge: ScreenEdge? = nil, profileID: UUID? = nil) {
        self.enabled = enabled; self.edge = edge; self.profileID = profileID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        edge = try? c.decodeIfPresent(ScreenEdge.self, forKey: .edge)
        profileID = try? c.decodeIfPresent(UUID.self, forKey: .profileID)
    }
}

/// Original values of the system Dock preferences we change when hiding it.
struct NativeDockBackup: Codable, Equatable {
    /// True while the system Dock is hidden by Hatch (so we restore it after a crash).
    var hiddenByHatch = false
    var autohide: Bool? = nil
    var autohideDelay: Double? = nil
    /// Token of the hide that owns this record; only that hide's watchdog may act on it.
    var owner: String? = nil
}

@MainActor
enum DockStores {
    static let settings = PersistedStore(name: "dock", default: DockSettings())
    static let profiles = PersistedStore(name: "dock-profiles", default: DockProfilesState())
}

extension DockMagnificationMode {
    var displayName: String {
        switch self {
        case .off: return "Off"
        case .normal: return "Normal"
        case .wavy: return "Wavy"
        case .bounce: return "Bounce"
        }
    }
}
