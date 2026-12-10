import AppKit
import Carbon.HIToolbox

/// An optional shortcut that encodes "none" as an explicit JSON `null`, so clearing a shortcut
/// whose default is set survives `ConfigCoding`'s merge-over-defaults decoding.
struct SwitcherShortcut: Codable, Equatable {
    var combo: KeyCombo?

    init(_ combo: KeyCombo?) { self.combo = combo }

    private enum CodingKeys: String, CodingKey { case combo }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        combo = try c.decodeIfPresent(KeyCombo.self, forKey: .combo)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(combo, forKey: .combo)   // writes null when cleared
    }
}

enum SwitcherLayoutStyle: String, Codable, CaseIterable, Identifiable {
    case grid, list
    var id: String { rawValue }
    var displayName: String { self == .grid ? "Previews" : "Compact list" }
}

enum SwitcherTitleStyle: String, Codable, CaseIterable, Identifiable {
    case above, embedded
    var id: String { rawValue }
    var displayName: String { self == .above ? "Above" : "Embedded" }
}

enum SwitcherScreenChoice: String, Codable, CaseIterable, Identifiable {
    case pointer, active
    var id: String { rawValue }
    var displayName: String { self == .pointer ? "Under pointer" : "With active window" }
}

enum SwitcherSearchActivation: String, Codable, CaseIterable, Identifiable {
    case slash, typing
    var id: String { rawValue }
    var displayName: String { self == .slash ? "Press /" : "Start typing" }
}

/// Window actions that can be bound to ⌘-letter keys inside the switcher.
enum SwitcherWindowAction: String, Codable, CaseIterable, Identifiable {
    case close, minimize, quit, forceQuit, hide, fullScreen, tileLeft, tileRight, maximize, center, nextDisplay
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .close: return "Close window"
        case .minimize: return "Minimize window"
        case .quit: return "Quit app"
        case .forceQuit: return "Force quit app"
        case .hide: return "Hide app"
        case .fullScreen: return "Toggle full screen"
        case .tileLeft: return "Tile left half"
        case .tileRight: return "Tile right half"
        case .maximize: return "Fill screen"
        case .center: return "Center"
        case .nextDisplay: return "Move to next display"
        }
    }

    /// Arranging actions bring the window forward and close the switcher; destructive ones
    /// keep the switcher open so several windows can be tidied in one go.
    var focusesWindow: Bool {
        switch self {
        case .close, .minimize, .quit, .forceQuit, .hide: return false
        case .fullScreen, .tileLeft, .tileRight, .maximize, .center, .nextDisplay: return true
        }
    }
}

struct SwitcherCustomAction: Codable, Equatable, Identifiable {
    var id: Int
    var enabled = false
    /// Single character pressed together with ⌘ (case-insensitive).
    var key = ""
    var action: SwitcherWindowAction = .close
}

struct SwitcherSettings: Codable, Equatable {
    var enabled = true
    var trigger: KeyCombo = .optionTab
    /// Extra shortcuts that open the switcher pre-filtered.
    /// Off by default inside Greptile HUD: ⌥` is the grave-accent dead key on many layouts.
    var currentAppShortcut = SwitcherShortcut(nil)
    var currentSpaceShortcut = SwitcherShortcut(nil)
    var currentDisplayShortcut = SwitcherShortcut(nil)
    /// A quick tap-and-release under this delay switches without ever showing the switcher.
    var showDelayMs: Double = 80

    var includeMinimized = true
    var includeHiddenApps = true
    var includeOtherSpaces = true
    var onePerApp = false
    var screen: SwitcherScreenChoice = .pointer

    var layout: SwitcherLayoutStyle = .grid
    var titleStyle: SwitcherTitleStyle = .above
    var cardWidth: Double = 300
    /// Largest share of the screen the switcher may cover.
    var maxScreenFraction: Double = 0.9
    var showTrafficLights = true
    var hoverToSelect = true
    var showStateBadges = true

    var searchActivation: SwitcherSearchActivation = .slash
    var showSearchHint = true

    var customActions: [SwitcherCustomAction] = (0..<3).map { SwitcherCustomAction(id: $0) }
}

struct CmdTabSettings: Codable, Equatable {
    var enabled = true
    var includeMinimized = true
    var nextWindow = SwitcherShortcut(KeyCombo(keyCode: UInt16(kVK_DownArrow), modifiers: .command))
    var nextWindowAlternate = SwitcherShortcut(KeyCombo(keyCode: UInt16(kVK_ANSI_Grave), modifiers: .command))
    var cardWidth: Double = 260
    var showTrafficLights = true
}

enum GestureDockClickAction: String, Codable, CaseIterable, Identifiable {
    case minimize, hide
    var id: String { rawValue }
    var displayName: String { self == .minimize ? "Minimize windows" : "Hide app" }
}

struct GestureSettings: Codable, Equatable {
    // System Dock icons
    /// ⌘/⌥⌘-right-click quits/force-quits without asking, so it's opt-in.
    var dockCommandRightClickQuit = false
    var dockClickToMinimize = false
    var dockClickAction: GestureDockClickAction = .minimize
    var dockScrollWheel = false
    var dockTrackpadSwipe = true
    var dockPinchToQuit = false

    // Dock locking
    var dockLock = false
    /// `NSScreen.stableID` of the display that keeps the Dock; empty = main display.
    var dockLockDisplayID = ""

    // Menu bar & title bar
    var menuBarGestures = false
    var titleBarGestures = false
    var titleBarHeight: Double = 32

    // Window snapping shortcuts: TilePosition.rawValue → shortcut
    var snapShortcuts: [String: KeyCombo] = [:]
    var nextDisplayShortcut: KeyCombo?
    var previousDisplayShortcut: KeyCombo?
}

@MainActor
enum SwitcherStores {
    static let switcher = PersistedStore(name: "switcher", default: SwitcherSettings())
    static let cmdTab = PersistedStore(name: "cmd-tab", default: CmdTabSettings())
    static let gestures = PersistedStore(name: "gestures", default: GestureSettings())
}
