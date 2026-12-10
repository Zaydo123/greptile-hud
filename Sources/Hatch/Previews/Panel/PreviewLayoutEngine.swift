import AppKit
import SwiftUI

/// Every dimension used by the preview panel. The layout engine and the views both read these,
/// so the panel size computed up front always matches what SwiftUI draws.
struct PreviewMetrics: Equatable {
    var scale: CGFloat = 1
    var cornerRadius: CGFloat = 22
    var roundedImages = true

    /// Transparent margin around the visible panel so its shadow isn't clipped by the window.
    static let shadowInset: CGFloat = 14
    static let rootSpace = "hatch.preview.root"

    init() {}

    init(appearance: AppearanceSettings) {
        scale = CGFloat(min(max(appearance.spacingScale, 0.4), 2))
        cornerRadius = CGFloat(appearance.cornerRadius)
        roundedImages = appearance.roundedPreviewCorners
    }

    var padding: CGFloat { max(6, (12 * scale).rounded()) }
    var spacing: CGFloat { max(4, (10 * scale).rounded()) }
    var sectionGap: CGFloat { max(4, (10 * scale).rounded()) }
    var cardPadding: CGFloat { max(3, (8 * scale).rounded()) }
    var titleGap: CGFloat { max(3, (6 * scale).rounded()) }
    var compactSpacing: CGFloat { max(3, (6 * scale).rounded()) }

    let headerHeight: CGFloat = 26
    let titleRowHeight: CGFloat = 28
    let compactRowHeight: CGFloat = 52
    let compactRowWidth: CGFloat = 360
    let minPanelWidth: CGFloat = 240
    let emptySize = CGSize(width: 300, height: 132)

    var panelRadius: CGFloat { cornerRadius }
    var cardRadius: CGFloat { max(5, cornerRadius - padding * 0.55) }
    var imageRadius: CGFloat { roundedImages ? max(3, cardRadius - cardPadding * 0.7) : 0 }

    func cardSize(image: CGSize, titleStyle: PreviewTitleStyle) -> CGSize {
        let title = titleStyle == .above ? titleRowHeight + titleGap : 0
        return CGSize(width: image.width + cardPadding * 2, height: image.height + title + cardPadding * 2)
    }
}

/// The resolved geometry of one panel state.
struct PreviewLayoutResult: Equatable {
    enum Mode: Equatable { case thumbnails, compact, large, empty, mediaOnly }

    var mode: Mode = .empty
    /// Lines are columns (dock on the left/right) instead of rows.
    var vertical = false
    var lines: [[CGWindowID]] = []
    var imageSizes: [CGWindowID: CGSize] = [:]
    /// Size of all cards together, and of the visible part (smaller only when `scrolls`).
    var cardsSize: CGSize = .zero
    var viewport: CGSize = .zero
    var scrolls = false
    var media: CGSize?
    var mediaPlacement: MediaPlacement = .above
    var titleStyle: PreviewTitleStyle = .above
    var metrics = PreviewMetrics()
    /// Visible panel size (without the shadow inset).
    var panelSize: CGSize = CGSize(width: 240, height: 120)
}

enum PreviewLayoutEngine {
    static let mediaWidth: CGFloat = 360
    static func mediaHeight(lyrics: Bool) -> CGFloat { lyrics ? 158 : 106 }

    /// Lays out `entries` for a panel that may be at most `available` large (visible size).
    static func compute(entries: [PreviewEntry], settings: PreviewSettings, appearance: AppearanceSettings,
                        edge: ScreenEdge, available: CGSize, media: CGSize?, mediaPlacement: MediaPlacement) -> PreviewLayoutResult {
        let m = PreviewMetrics(appearance: appearance)
        var r = PreviewLayoutResult()
        r.metrics = m
        r.titleStyle = settings.titleStyle
        r.media = media
        r.mediaPlacement = mediaPlacement

        var chromeH = m.padding * 2 + m.headerHeight + m.sectionGap
        if let media, mediaPlacement != .replace, !entries.isEmpty { chromeH += media.height + m.sectionGap }
        let chromeW = m.padding * 2
        let avail = CGSize(width: max(140, available.width - chromeW), height: max(90, available.height - chromeH))

        if media != nil && (mediaPlacement == .replace || entries.isEmpty) {
            r.mode = .mediaOnly
        } else if entries.isEmpty {
            r.mode = .empty
            r.viewport = m.emptySize
            r.cardsSize = m.emptySize
        } else {
            let compact = settings.layout == .compactList
                || (settings.autoCompact && entries.count > max(1, settings.autoCompactThreshold))
            if compact {
                layoutCompact(&r, entries: entries, metrics: m, available: avail)
            } else {
                layoutGrid(&r, entries: entries, settings: settings, metrics: m, edge: edge, available: avail,
                           large: settings.layout == .largePreviews)
            }
        }

        var width = max(m.minPanelWidth, r.viewport.width) + chromeW
        if let media { width = max(width, media.width + chromeW) }
        var height = m.padding * 2 + m.headerHeight
        if r.mode != .mediaOnly { height += m.sectionGap + r.viewport.height }
        if let media { height += m.sectionGap + media.height }
        width = min(width, max(available.width, m.minPanelWidth))
        r.panelSize = CGSize(width: width.rounded(.up), height: height.rounded(.up))
        return r
    }

    // MARK: Compact list

    private static func layoutCompact(_ r: inout PreviewLayoutResult, entries: [PreviewEntry], metrics m: PreviewMetrics, available: CGSize) {
        r.mode = .compact
        r.vertical = false
        r.lines = entries.map { [$0.id] }
        let n = CGFloat(entries.count)
        let total = n * m.compactRowHeight + (n - 1) * m.compactSpacing
        let width = min(m.compactRowWidth, available.width)
        r.cardsSize = CGSize(width: width, height: total)
        r.scrolls = total > available.height
        r.viewport = CGSize(width: width, height: min(total, available.height))
    }

    // MARK: Thumbnails / large previews

    private struct Arrangement {
        var lines: [[CGWindowID]]
        var imageSizes: [CGWindowID: CGSize]
        var size: CGSize
    }

    private static func layoutGrid(_ r: inout PreviewLayoutResult, entries: [PreviewEntry], settings: PreviewSettings,
                                   metrics m: PreviewMetrics, edge: ScreenEdge, available: CGSize, large: Bool) {
        r.mode = large ? .large : .thumbnails
        let vertical = edge.isVertical && !large
        r.vertical = vertical
        let factor: CGFloat = large ? 1.6 : 1
        let base = CGSize(width: CGFloat(settings.previewWidth) * factor, height: CGFloat(settings.effectiveHeight) * factor)
        let maxPerLine = large ? 2 : max(1, settings.maxColumns)

        func imageSize(_ e: PreviewEntry, _ k: CGFloat) -> CGSize {
            let w = base.width * k, h = base.height * k
            guard settings.dynamicSizing else { return CGSize(width: w.rounded(), height: h.rounded()) }
            let a = min(max(e.aspect, 0.3), 4)
            if vertical {
                return CGSize(width: w.rounded(), height: min(max(w / a, h * 0.5), h * 1.8).rounded())
            }
            return CGSize(width: min(max(h * a, w * 0.5), w * 1.8).rounded(), height: h.rounded())
        }

        func arrange(_ k: CGFloat, _ perLine: Int) -> Arrangement {
            var lines: [[CGWindowID]] = []
            var sizes: [CGWindowID: CGSize] = [:]
            var main: [CGFloat] = [], cross: [CGFloat] = []
            for start in stride(from: 0, to: entries.count, by: perLine) {
                let chunk = entries[start..<min(start + perLine, entries.count)]
                var lineMain: CGFloat = 0, lineCross: CGFloat = 0
                for (i, e) in chunk.enumerated() {
                    let img = imageSize(e, k)
                    sizes[e.id] = img
                    let card = m.cardSize(image: img, titleStyle: settings.titleStyle)
                    lineMain += (vertical ? card.height : card.width) + (i > 0 ? m.spacing : 0)
                    lineCross = max(lineCross, vertical ? card.width : card.height)
                }
                lines.append(chunk.map(\.id))
                main.append(lineMain)
                cross.append(lineCross)
            }
            let mainTotal = main.max() ?? 0
            let crossTotal = cross.reduce(0, +) + CGFloat(max(0, cross.count - 1)) * m.spacing
            let size = vertical ? CGSize(width: crossTotal, height: mainTotal) : CGSize(width: mainTotal, height: crossTotal)
            return Arrangement(lines: lines, imageSizes: sizes, size: size)
        }

        func fits(_ a: Arrangement) -> Bool { a.size.width <= available.width + 0.5 && a.size.height <= available.height + 0.5 }
        func fitScale(_ a: Arrangement) -> CGFloat {
            min(available.width / max(a.size.width, 1), available.height / max(a.size.height, 1), 1)
        }

        // 1) Full size with up to `maxPerLine` per line, or fewer per line if that's what fits.
        let perLineStart = min(maxPerLine, entries.count)
        var chosen: Arrangement?
        var bestPerLine = perLineStart
        var bestScale: CGFloat = 0
        for p in stride(from: perLineStart, through: 1, by: -1) {
            let a = arrange(1, p)
            if fits(a) { chosen = a; break }
            let s = fitScale(a)
            if s > bestScale + 0.001 { bestScale = s; bestPerLine = p }
        }

        // 2) Otherwise shrink the images until everything fits (down to a readable minimum).
        let minScale: CGFloat = 0.4
        var arrangement: Arrangement
        if let chosen {
            arrangement = chosen
        } else {
            var k = max(minScale, bestScale)
            arrangement = arrange(k, bestPerLine)
            var guardCount = 0
            while !fits(arrangement), k > minScale, guardCount < 40 {
                k = max(minScale, k * 0.97)
                arrangement = arrange(k, bestPerLine)
                guardCount += 1
            }
        }

        r.lines = arrangement.lines
        r.imageSizes = arrangement.imageSizes
        r.cardsSize = arrangement.size
        r.scrolls = !fits(arrangement)
        r.viewport = CGSize(width: min(arrangement.size.width, available.width),
                            height: min(arrangement.size.height, available.height))
    }

    /// Largest visible panel size that fits next to `anchor` on `screen`.
    static func availableSize(anchor: CGRect, edge: ScreenEdge, screen: NSScreen?) -> CGSize {
        guard let screen else { return CGSize(width: 1200, height: 700) }
        let vf = screen.visibleFrame
        let margin: CGFloat = 10
        let inset = PreviewMetrics.shadowInset
        var size: CGSize
        switch edge {
        case .bottom:
            size = CGSize(width: vf.width - margin * 2, height: vf.maxY - margin - (anchor.maxY + inset))
        case .top:
            size = CGSize(width: vf.width - margin * 2, height: (anchor.minY - inset) - (vf.minY + margin))
        case .left:
            size = CGSize(width: vf.maxX - margin - (anchor.maxX + inset), height: vf.height - margin * 2)
        case .right:
            size = CGSize(width: (anchor.minX - inset) - (vf.minX + margin), height: vf.height - margin * 2)
        }
        return CGSize(width: max(size.width, 260), height: max(size.height, 160))
    }
}

extension CGSize {
    /// Largest size with `aspect` (w/h) that fits inside `box`.
    static func previewFitting(aspect: CGFloat, in box: CGSize) -> CGSize {
        guard aspect > 0, box.width > 0, box.height > 0 else { return box }
        if box.width / box.height > aspect {
            return CGSize(width: (box.height * aspect).rounded(), height: box.height)
        }
        return CGSize(width: box.width, height: (box.width / aspect).rounded())
    }
}
