import AppKit
import SwiftUI

/// Root of the switcher / Cmd-Tab panel: optional search pill above a Hatch surface of cards.
struct SwitcherRootView: View {
    @ObservedObject var model: SwitcherModel

    var body: some View {
        let m = model.metrics
        VStack(spacing: m.pillGap) {
            if m.showPill {
                SwitcherSearchPill(model: model)
                    .frame(width: m.pillSize.width, height: m.pillSize.height)
            }
            VStack(alignment: .leading, spacing: 0) {
                if let app = model.headerApp, m.appHeaderHeight > 0 {
                    HStack(spacing: 8) {
                        AppIconView(app: app, size: 22)
                        Text(app.localizedName ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    }
                    .padding(.horizontal, m.outerPadding + 2)
                    .frame(height: m.appHeaderHeight, alignment: .bottom)
                }
                SwitcherCardsView(model: model)
            }
            .frame(width: m.surfaceSize.width, height: m.surfaceSize.height, alignment: .topLeading)
            .background(HatchBackground())
        }
        .padding(SwitcherMetrics.shadowMargin)
        .frame(width: m.panelSize.width, height: m.panelSize.height, alignment: .top)
    }
}

private struct SwitcherCardsView: View {
    @ObservedObject var model: SwitcherModel

    var body: some View {
        let m = model.metrics
        if model.items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: model.searching ? "magnifyingglass" : "macwindow.on.rectangle")
                    .font(.system(size: 24, weight: .light))
                Text(model.searching ? "No matching windows" : "No open windows")
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !m.scrolls {
            grid(m)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) { grid(m) }
                    .compatOnChange(of: model.selection) { _, new in
                        withAnimation(Appearance.current.animation()) { proxy.scrollTo(new, anchor: .center) }
                    }
                    .onAppear { proxy.scrollTo(model.selection, anchor: .center) }
            }
        }
    }

    /// Cards in rows. Wrapped in a ScrollView only when they can't all fit (`metrics.scrolls`).
    private func grid(_ m: SwitcherMetrics) -> some View {
        VStack(alignment: .leading, spacing: m.spacing) {
            ForEach(Array(m.rowRanges.enumerated()), id: \.offset) { _, range in
                HStack(spacing: m.spacing) {
                    ForEach(Array(range), id: \.self) { i in
                        if let item = model.items[switcherSafe: i] {
                            card(item, index: i, metrics: m).id(i)
                        }
                    }
                }
            }
        }
        .padding(m.outerPadding)
    }

    @ViewBuilder
    private func card(_ item: SwitcherItem, index i: Int, metrics m: SwitcherMetrics) -> some View {
        let selected = model.showsSelection && i == model.selection
        let buttons = SwitcherCardButtons(
            close: { model.onButton?(i, .close) },
            minimize: { model.onButton?(i, .minimize) },
            zoom: { model.onButton?(i, .zoom) })
        Group {
            if m.style == .list {
                SwitcherListRow(item: item, selected: selected, metrics: m, showTrafficLights: model.showTrafficLights,
                                showBadges: model.showBadges, buttons: buttons)
            } else {
                SwitcherCard(item: item, image: model.image(for: item.id), selected: selected, metrics: m,
                             showTrafficLights: model.showTrafficLights, showBadges: model.showBadges, buttons: buttons)
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in if inside { model.onHover?(i) } }
        .onTapGesture { model.onSelect?(i) }
    }
}

struct SwitcherCardButtons {
    var close: () -> Void
    var minimize: () -> Void
    var zoom: () -> Void
}

/// A window card: header + live thumbnail.
struct SwitcherCard: View {
    let item: SwitcherItem
    let image: CGImage?
    let selected: Bool
    let metrics: SwitcherMetrics
    var showTrafficLights = true
    var showBadges = true
    let buttons: SwitcherCardButtons
    @ObservedObject private var appearance = Appearance.store
    @State private var hovering = false

    var body: some View {
        let m = metrics
        content
            .padding(m.cardPadding)
            .frame(width: m.cardSize.width, height: m.cardSize.height)
            .background(CardBackground(selected: selected, hovered: hovering, cornerRadius: m.cornerRadius))
            .opacity(selected ? 1 : appearance.value.unselectedOpacity)
            .onHover { hovering = $0 }
            .hatchAnimation(value: selected)
    }

    @ViewBuilder private var content: some View {
        let m = metrics
        switch m.style {
        case .embedded:
            ZStack(alignment: .top) {
                thumbnail
                HStack(alignment: .center, spacing: 6 * m.scale) {
                    if showTrafficLights { lights }
                    Spacer(minLength: 4)
                    appLabel
                        .padding(.horizontal, 8 * m.scale).padding(.vertical, 4 * m.scale)
                        .background(Capsule().fill(.ultraThinMaterial))
                }
                .padding(8 * m.scale)
            }
        case .pill:
            VStack(spacing: m.headerGap) {
                HStack(spacing: 8 * m.scale) {
                    if showTrafficLights { lights }
                    Spacer(minLength: 4)
                    TitlePill(text: item.window.displayTitle, font: .system(size: max(10, 13 * m.scale), weight: .medium))
                }
                .frame(height: m.headerHeight)
                thumbnail
            }
        default:
            VStack(spacing: m.headerGap) {
                HStack(spacing: 8 * m.scale) {
                    if showTrafficLights { lights }
                    Spacer(minLength: 4)
                    appLabel.layoutPriority(1)
                }
                .frame(height: m.headerHeight)
                thumbnail
            }
        }
    }

    private var lights: some View {
        TrafficLights(onClose: buttons.close, onMinimize: buttons.minimize, onZoom: buttons.zoom,
                      size: max(8, 11 * metrics.scale))
    }

    private var appLabel: some View {
        let s = metrics.scale
        return HStack(spacing: 7 * s) {
            AppIconView(app: item.window.app, size: max(16, 28 * s))
            VStack(alignment: .leading, spacing: 0) {
                Text(item.window.appName)
                    .font(.system(size: max(10, 14 * s), weight: .semibold))
                    .lineLimit(1)
                Text(item.window.displayTitle)
                    .font(.system(size: max(9, 12 * s)))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var thumbnail: some View {
        SwitcherThumbnail(item: item, image: image, size: metrics.style == .embedded
                          ? CGSize(width: metrics.cardSize.width - metrics.cardPadding * 2,
                                   height: metrics.cardSize.height - metrics.cardPadding * 2)
                          : metrics.thumbSize,
                          cornerRadius: max(6, metrics.cornerRadius - metrics.cardPadding / 2),
                          showBadges: showBadges)
    }
}

struct SwitcherThumbnail: View {
    let item: SwitcherItem
    let image: CGImage?
    let size: CGSize
    let cornerRadius: CGFloat
    var showBadges = true
    @ObservedObject private var appearance = Appearance.store

    var body: some View {
        let radius = appearance.value.roundedPreviewCorners ? cornerRadius : 2
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                AppIconView(app: item.window.app, size: min(size.width, size.height) * 0.42)
                    .opacity(0.9)
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .bottomTrailing) {
            if showBadges { SwitcherStateBadges(item: item).padding(6) }
        }
    }
}

/// Small markers for minimized windows, hidden apps, other Spaces and grouped windows.
struct SwitcherStateBadges: View {
    let item: SwitcherItem

    var body: some View {
        let w = item.window
        HStack(spacing: 4) {
            if item.windowCount > 1 {
                Text("\(item.windowCount)").font(.system(size: 11, weight: .bold)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .help("\(item.windowCount) windows")
            }
            if w.isMinimized { badge("minus", "Minimized") }
            else if w.isAppHidden { badge("eye.slash", "App hidden") }
            else if !w.isOnScreen { badge("square.on.square", "On another Space") }
            if w.isFullscreen { badge("arrow.up.left.and.arrow.down.right", "Full screen") }
        }
    }

    private func badge(_ symbol: String, _ help: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .bold))
            .frame(width: 20, height: 20)
            .background(Circle().fill(.ultraThinMaterial))
            .help(help)
    }
}

/// Compact list layout row (icon, names, traffic lights).
struct SwitcherListRow: View {
    let item: SwitcherItem
    let selected: Bool
    let metrics: SwitcherMetrics
    var showTrafficLights = true
    var showBadges = true
    let buttons: SwitcherCardButtons
    @ObservedObject private var appearance = Appearance.store
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(app: item.window.app, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.window.appName).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(item.window.displayTitle).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if showBadges { SwitcherStateBadges(item: item) }
            if showTrafficLights {
                TrafficLights(onClose: buttons.close, onMinimize: buttons.minimize, onZoom: buttons.zoom, size: 11)
            }
        }
        .padding(.horizontal, 12)
        .frame(width: metrics.cardSize.width, height: metrics.cardSize.height)
        .background(CardBackground(selected: selected, hovered: hovering, cornerRadius: 14))
        .opacity(selected ? 1 : appearance.value.unselectedOpacity)
        .onHover { hovering = $0 }
    }
}

/// "Press / to search windows…" pill; shows the live query while searching.
struct SwitcherSearchPill: View {
    @ObservedObject var model: SwitcherModel
    @ObservedObject private var appearance = Appearance.store

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium))
                .foregroundStyle(model.searching ? .primary : .secondary)
            if model.searching {
                HStack(spacing: 1) {
                    Text(model.query.isEmpty ? "" : model.query).lineLimit(1).truncationMode(.head)
                    SwitcherCaret(color: appearance.value.highlightColor)
                    if model.query.isEmpty {
                        Text("Search windows…").foregroundStyle(.secondary).padding(.leading, 3)
                    }
                }
                Spacer(minLength: 6)
                Text(model.items.count == 1 ? "1 window" : "\(model.items.count) windows")
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            } else {
                Text(model.searchHint).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 15))
        .padding(.horizontal, 16)
        .background(HatchBackground(cornerRadius: 20))
    }
}

private struct SwitcherCaret: View {
    let color: Color
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let on = Int(ctx.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 2, height: 17).opacity(on ? 1 : 0)
        }
    }
}
