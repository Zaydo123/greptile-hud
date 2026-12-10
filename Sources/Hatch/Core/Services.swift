import AppKit

/// Contracts between feature modules. A module implements a protocol and assigns itself to
/// `Services` in its `start()`; other modules call through `Services` and must handle nil
/// (feature disabled / not started). This keeps modules decoupled and independently buildable.

/// Window previews + Folder Pop + media controls shown next to a Dock icon (system or Hatch Dock).
@MainActor
protocol PreviewPresenting: AnyObject {
    /// Show window previews for an app. `anchor` is the icon frame in Cocoa coordinates and
    /// `edge` is the screen edge the dock sits on (previews open on the opposite side).
    func showWindows(for app: NSRunningApplication, anchor: CGRect, edge: ScreenEdge)
    /// Show the Folder Pop browser for a folder.
    func showFolder(_ url: URL, anchor: CGRect, edge: ScreenEdge)
    /// Ask to hide. Implementations should keep the panel open while the pointer is inside it
    /// and use a short grace delay so the pointer can travel from icon to panel.
    func requestHide()
    func hideImmediately()
    var isVisible: Bool { get }
    /// True while the pointer is inside a preview panel.
    var containsMouse: Bool { get }
}

/// The window switcher (Alt-Tab).
@MainActor
protocol SwitcherPresenting: AnyObject {
    /// Open the switcher in "sticky" mode (stays open until a choice or Esc), e.g. from a menu.
    func showSwitcher(scope: WindowScope)
}

/// Hatch's replacement Dock (Pro-equivalent feature set).
@MainActor
protocol DockPresenting: AnyObject {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool)
    /// Profile names available to switch to, and the active one.
    var profileNames: [String] { get }
    var activeProfileName: String? { get }
    func activateProfile(named: String)
}

@MainActor
enum Services {
    static weak var previews: PreviewPresenting?
    static weak var switcher: SwitcherPresenting?
    static weak var dock: DockPresenting?
}
