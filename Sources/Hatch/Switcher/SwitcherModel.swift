import AppKit
import Combine

/// One card in the switcher (or the Cmd-Tab panel).
struct SwitcherItem: Identifiable, Equatable {
    var window: WindowInfo
    /// In "one card per app" mode, how many windows the app has.
    var windowCount = 1
    var id: CGWindowID { window.id }
}

enum SwitcherCardStyle: Equatable {
    /// App icon, app name and title in a header row above the thumbnail (switcher default).
    case above
    /// Header floats over the top of the thumbnail.
    case embedded
    /// Traffic lights plus a title pill above the thumbnail (Cmd-Tab panel).
    case pill
    /// Compact one-line rows without thumbnails.
    case list
}

/// All sizes the views need, already multiplied by the fit scale, so views use fixed frames
/// and the panel size is known before SwiftUI lays anything out.
struct SwitcherMetrics: Equatable {
    var style: SwitcherCardStyle = .above
    var scale: CGFloat = 1
    var columns = 1
    var rowRanges: [Range<Int>] = []
    var scrolls = false
    var cardSize = CGSize(width: 320, height: 240)
    var thumbSize = CGSize(width: 300, height: 180)
    var headerHeight: CGFloat = 40
    var headerGap: CGFloat = 8
    var cardPadding: CGFloat = 10
    var spacing: CGFloat = 14
    var outerPadding: CGFloat = 16
    var cornerRadius: CGFloat = 16
    /// Height of the app header row (Cmd-Tab panel), 0 when absent.
    var appHeaderHeight: CGFloat = 0
    /// The background surface holding the cards (visible viewport when scrolling).
    var surfaceSize = CGSize(width: 360, height: 120)
    var showPill = false
    var pillSize = CGSize(width: 380, height: 40)
    var pillGap: CGFloat = 12

    static let shadowMargin: CGFloat = 28

    var panelSize: CGSize {
        let w = max(surfaceSize.width, showPill ? pillSize.width : 0) + Self.shadowMargin * 2
        let h = surfaceSize.height + (showPill ? pillSize.height + pillGap : 0) + Self.shadowMargin * 2
        return CGSize(width: ceil(w), height: ceil(h))
    }

    /// - Parameters:
    ///   - baseWidth: thumbnail width at scale 1 (user setting).
    ///   - available: the largest surface size allowed (already excluding the pill).
    static func make(count: Int, style: SwitcherCardStyle, baseWidth: CGFloat, available: CGSize,
                     showPill: Bool, appHeader: Bool = false, spacingScale: CGFloat = 1) -> SwitcherMetrics {
        var m = SwitcherMetrics()
        m.style = style
        m.showPill = showPill
        let outer: CGFloat = 16 * spacingScale
        let appHeaderH: CGFloat = appHeader ? 30 : 0
        let inner = CGSize(width: max(100, available.width - outer * 2),
                           height: max(80, available.height - outer * 2 - appHeaderH))

        // Base (scale 1) card geometry.
        let pad: CGFloat = 10, gap: CGFloat = 8
        let spacing: CGFloat = (style == .list ? 6 : 14) * spacingScale
        var thumb = CGSize(width: baseWidth, height: (baseWidth * 0.6).rounded())
        var header: CGFloat
        var card: CGSize
        switch style {
        case .above:
            header = 40
            card = CGSize(width: thumb.width + pad * 2, height: thumb.height + pad * 2 + header + gap)
        case .pill:
            header = 32
            card = CGSize(width: thumb.width + pad * 2, height: thumb.height + pad * 2 + header + gap)
        case .embedded:
            header = 0
            card = CGSize(width: thumb.width + pad * 2, height: thumb.height + pad * 2)
        case .list:
            header = 0
            thumb = .zero
            card = CGSize(width: 520, height: 56)
        }

        let fit = SwitcherGridLayout.fit(count: count, itemSize: card, spacing: spacing, available: inner,
                                         minScale: style == .list ? 1 : 0.45, maxScale: 1,
                                         maxColumns: style == .list ? 1 : nil)
        let s = fit.scale
        m.scale = s
        m.columns = fit.columns
        m.rowRanges = fit.rowRanges
        m.scrolls = fit.scrolls
        m.cardPadding = (pad * s).rounded()
        m.headerGap = (gap * s).rounded()
        m.headerHeight = (header * s).rounded()
        m.thumbSize = CGSize(width: (thumb.width * s).rounded(), height: (thumb.height * s).rounded())
        m.cardSize = CGSize(width: (card.width * s).rounded(), height: (card.height * s).rounded())
        m.spacing = (spacing * s).rounded()
        m.outerPadding = outer
        m.cornerRadius = max(8, (16 * s).rounded())
        m.appHeaderHeight = appHeaderH

        if count == 0 {
            m.surfaceSize = CGSize(width: 360, height: 110)
        } else {
            let cols = CGFloat(fit.columns)
            let rows = CGFloat(fit.scrolls ? fit.visibleRows : fit.rows)
            let w = cols * m.cardSize.width + (cols - 1) * m.spacing + outer * 2
            let h = rows * m.cardSize.height + (rows - 1) * m.spacing + outer * 2 + appHeaderH
            m.surfaceSize = CGSize(width: max(w, appHeader ? 240 : 0), height: h)
        }
        m.pillSize = CGSize(width: min(420, max(300, m.surfaceSize.width * 0.45)), height: 40)
        return m
    }
}

enum SwitcherCardButton { case close, minimize, zoom }

/// Observable state behind the switcher and Cmd-Tab panels.
@MainActor
final class SwitcherModel: ObservableObject {
    @Published var items: [SwitcherItem] = []
    @Published var selection = 0
    @Published var searching = false
    @Published var query = ""
    @Published var images: [CGWindowID: CGImage] = [:]
    @Published var metrics = SwitcherMetrics()
    @Published var headerApp: NSRunningApplication?
    @Published var searchHint = "Press / to search windows…"
    @Published var showTrafficLights = true
    @Published var showBadges = true
    /// Cmd-Tab panel highlights only once the user moves through windows.
    @Published var showsSelection = true

    var onSelect: ((Int) -> Void)?
    var onHover: ((Int) -> Void)?
    var onButton: ((Int, SwitcherCardButton) -> Void)?

    var selectedItem: SwitcherItem? { items[switcherSafe: selection] }

    func image(for id: CGWindowID) -> CGImage? { images[id] ?? Thumbnailer.shared.cached(id) }

    func loadCachedImages() {
        var imgs: [CGWindowID: CGImage] = [:]
        for item in items { if let c = Thumbnailer.shared.cached(item.id) { imgs[item.id] = c } }
        images = imgs
    }
}
