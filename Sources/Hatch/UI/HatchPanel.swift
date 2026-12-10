import AppKit
import SwiftUI

/// Borderless, non-activating floating panel used for every overlay (dock previews, switcher,
/// folder pop, our replacement dock, widgets). It never steals focus from the user's app
/// unless `acceptsKey` is set (e.g. to type into the switcher's search field).
final class HatchPanel: NSPanel {
    var acceptsKey = false
    var onKeyDown: ((NSEvent) -> Bool)?

    init(level: NSWindow.Level = .popUpMenu, acceptsKey: Bool = false) {
        self.acceptsKey = acceptsKey
        liftsAboveHUD = level.rawValue >= NSWindow.Level.popUpMenu.rawValue
        super.init(contentRect: .zero,
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: true)
        self.level = level
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Note: `isFloatingPanel = true` above resets the level to `.floating`; that effective
        // level is what standalone Hatch has always used, so it's the base we keep.
        baseLevel = self.level
    }

    /// The level this overlay normally uses. Only while Greptile HUD's own (screen-saver level)
    /// panel is on screen are menu-level overlays lifted above it — otherwise a pinned HUD would
    /// cover the switcher and previews, and at other times they stay at their ordinary level.
    private var baseLevel: NSWindow.Level = .floating
    /// Whether this overlay was requested at menu level or above (switcher, previews, popovers).
    private let liftsAboveHUD: Bool

    /// Picks the level for the next show. A level set explicitly by the owner (e.g. the
    /// expanded preview sits one below its preview panel) is left alone.
    private func updateLevelForShow() {
        guard level == baseLevel || level == .aboveHUD else { return }
        let lift = liftsAboveHUD && HatchFeature.shared.hudVisible()
        let want = lift ? NSWindow.Level.aboveHUD : baseLevel
        if level != want { level = want }
    }

    // `orderFrontRegardless()` doesn't route through `order(_:relativeTo:)`, so both are covered.
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place != .out { updateLevelForShow() }
        super.order(place, relativeTo: otherWin)
    }

    override func orderFrontRegardless() {
        updateLevelForShow()
        super.orderFrontRegardless()
    }

    override var canBecomeKey: Bool { acceptsKey }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }

    /// Replace the panel content with a SwiftUI view.
    func setRoot<V: View>(_ view: V) {
        let hosting = NSHostingView(rootView: AnyView(ThemedRoot(content: view)))
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear
        contentView = hosting
    }

    /// Show without activating Hatch.
    func present(frame: CGRect) {
        setFrame(frame, display: true)
        if acceptsKey { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
    }

    func dismiss() { orderOut(nil) }
}

/// Applies the user's light/dark preference and keeps it live when it changes.
private struct ThemedRoot<Content: View>: View {
    let content: Content
    @ObservedObject private var appearance = Appearance.store
    var body: some View { content.preferredColorScheme(appearance.value.theme.colorScheme) }
}

/// Places a panel of `size` next to an anchor rect (Cocoa coordinates) on `edge`, kept inside the screen.
enum PanelPlacement {
    static func frame(size: CGSize, anchor: CGRect, edge: ScreenEdge, gap: CGFloat = 8, screen: NSScreen?) -> CGRect {
        var origin: CGPoint
        switch edge {
        case .bottom: origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + gap)
        case .top: origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.minY - gap - size.height)
        case .left: origin = CGPoint(x: anchor.maxX + gap, y: anchor.midY - size.height / 2)
        case .right: origin = CGPoint(x: anchor.minX - gap - size.width, y: anchor.midY - size.height / 2)
        }
        let bounds = (screen ?? NSScreen.containing(cocoaPoint: anchor.center) ?? NSScreen.main)?.frame ?? .zero
        let margin: CGFloat = 6
        origin.x = min(max(origin.x, bounds.minX + margin), bounds.maxX - size.width - margin)
        origin.y = min(max(origin.y, bounds.minY + margin), bounds.maxY - size.height - margin)
        return CGRect(origin: origin, size: size)
    }
}
