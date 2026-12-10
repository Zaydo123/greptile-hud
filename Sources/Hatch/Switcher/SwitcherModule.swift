import AppKit

/// Entry point for the Switcher feature module. Called once from AppDelegate after launch.
///
/// Owns the window switcher (Alt-Tab), the Cmd-Tab enhancement, Dock / menu-bar / title-bar
/// gestures with Dock locking, and window snapping shortcuts. All input goes through the shared
/// `InputTap`; each feature checks its own settings per event, so toggling a setting takes
/// effect immediately without restarting anything.
@MainActor
enum SwitcherModule {
    private static var switcher: SwitcherController?
    private static var cmdTab: CmdTabEnhancer?
    private static var gestures: GestureController?
    private static var snapping: SnapShortcutController?

    static func start() {
        guard switcher == nil else { return }
        SwitcherSettingsPanes.register()

        let s = SwitcherController()
        s.start()
        switcher = s
        Services.switcher = s

        let c = CmdTabEnhancer()
        c.start()
        cmdTab = c

        let g = GestureController()
        g.start()
        gestures = g

        let k = SnapShortcutController()
        k.start()
        snapping = k
    }

    static func stop() {
        switcher?.stop()
        cmdTab?.stop()
        gestures?.stop()
        snapping?.stop()
        switcher = nil
        cmdTab = nil
        gestures = nil
        snapping = nil
        Services.switcher = nil
    }
}
