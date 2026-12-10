import AppKit
import SwiftUI

/// One window in the Thumbnails / Large Previews layouts.
struct PreviewWindowCard: View {
    let entry: PreviewEntry
    let imageSize: CGSize
    let image: CGImage?
    let appIcon: NSImage?
    let isHovered: Bool
    let isDimmed: Bool
    let large: Bool
    let metrics: PreviewMetrics
    let settings: PreviewSettings
    let nudge: CGSize
    weak var interaction: PreviewInteraction?

    @ObservedObject private var appearance = Appearance.store
    @State private var dragOffset: CGSize = .zero
    @State private var shake = PreviewShakeTracker()

    var body: some View {
        VStack(spacing: metrics.titleGap) {
            if settings.titleStyle == .above {
                PreviewTitleRow(entry: entry, isHovered: isHovered, large: large, embedded: false,
                                settings: settings, interaction: interaction)
                    .frame(width: imageSize.width, height: metrics.titleRowHeight)
            }
            thumbnail
        }
        .padding(metrics.cardPadding)
        .background(CardBackground(selected: isHovered, hovered: isHovered, cornerRadius: metrics.cardRadius))
        .contentShape(RoundedRectangle(cornerRadius: metrics.cardRadius, style: .continuous))
        .background(PreviewRegionReporter(region: .card(entry.id)))
        .opacity(isDimmed ? appearance.value.unselectedOpacity : 1)
        .offset(x: dragOffset.width + nudge.width, y: dragOffset.height + nudge.height)
        .onTapGesture { interaction?.focus(entry.id) }
        .simultaneousGesture(shakeGesture)
        .help(entry.title)
    }

    private var thumbnail: some View {
        PreviewThumbnailImage(image: image, aspect: entry.aspect, box: imageSize, radius: metrics.imageRadius,
                              icon: appIcon, faded: entry.isMinimized || entry.isAppHidden)
            .frame(width: imageSize.width, height: imageSize.height)
            .overlay(alignment: .bottomLeading) {
                if settings.showBadges { PreviewBadges(entry: entry).padding(7) }
            }
            .overlay(alignment: .top) {
                if settings.titleStyle != .above {
                    PreviewTitleRow(entry: entry, isHovered: isHovered, large: large, embedded: true,
                                    settings: settings, interaction: interaction)
                        .padding(6)
                        .frame(width: imageSize.width)
                }
            }
    }

    private var shakeGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                guard settings.shakeToFocus else { return }
                dragOffset = CGSize(width: v.translation.width * 0.22, height: v.translation.height * 0.22)
                if shake.feed(v.translation, time: v.time.timeIntervalSinceReferenceDate) {
                    interaction?.shake(entry.id)
                }
            }
            .onEnded { _ in
                shake.reset()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { dragOffset = .zero }
            }
    }
}

/// Title pill + traffic lights. "Above" sits in its own row; embedded floats over the image.
struct PreviewTitleRow: View {
    let entry: PreviewEntry
    let isHovered: Bool
    let large: Bool
    let embedded: Bool
    let settings: PreviewSettings
    weak var interaction: PreviewInteraction?

    var body: some View {
        HStack(spacing: 6) {
            if settings.buttonPlacement == .leading { lights }
            if settings.titleStyle != .hidden {
                TitlePill(text: entry.title, font: .system(size: large ? 13.5 : 12.5, weight: .medium))
                    .background(embedded ? AnyView(Capsule().fill(.ultraThinMaterial)) : AnyView(EmptyView()))
                    .layoutPriority(0)
            }
            Spacer(minLength: 4)
            if settings.buttonPlacement == .trailing { lights }
        }
    }

    @ViewBuilder private var lights: some View {
        if showLights {
            PreviewTrafficLights(entry: entry, settings: settings, interaction: interaction, size: large ? 13 : 12)
                .background(embedded ? AnyView(Capsule().fill(.ultraThinMaterial)) : AnyView(EmptyView()))
                .fixedSize()
                .transition(.opacity)
        }
    }

    private var showLights: Bool {
        guard settings.anyCardButton else { return false }
        return settings.buttonVisibility == .always || isHovered
    }
}

struct PreviewTrafficLights: View {
    let entry: PreviewEntry
    let settings: PreviewSettings
    weak var interaction: PreviewInteraction?
    var size: CGFloat = 12

    var body: some View {
        let id = entry.id
        TrafficLights(onClose: settings.showCloseButton ? { interaction?.close(id) } : nil,
                      onMinimize: settings.showMinimizeButton ? { interaction?.toggleMinimize(id) } : nil,
                      onZoom: settings.showZoomButton ? { interaction?.zoom(id) } : nil,
                      size: size)
    }
}

/// The window image, aspect-fit inside its box, or a placeholder while there is none.
struct PreviewThumbnailImage: View {
    let image: CGImage?
    let aspect: CGFloat
    let box: CGSize
    let radius: CGFloat
    let icon: NSImage?
    var faded = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
                    .opacity(faded ? 0.72 : 1)
            } else {
                let fitted = CGSize.previewFitting(aspect: aspect, in: box)
                shape.fill(Color.primary.opacity(0.07))
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                    .overlay {
                        if let icon {
                            Image(nsImage: icon).resizable().interpolation(.high)
                                .frame(width: min(64, min(fitted.width, fitted.height) * 0.38),
                                       height: min(64, min(fitted.width, fitted.height) * 0.38))
                                .opacity(0.8)
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
            }
        }
        .frame(width: box.width, height: box.height)
    }
}

/// Small status capsules: minimized / hidden app / other Space / full screen.
struct PreviewBadges: View {
    let entry: PreviewEntry
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            if entry.isMinimized { badge("Minimized", "minus.circle.fill") }
            if entry.isAppHidden { badge("Hidden", "eye.slash.fill") }
            if entry.isOtherSpace { badge(entry.isFullscreen ? "Full Screen" : "Other Space",
                                          entry.isFullscreen ? "arrow.up.left.and.arrow.down.right" : "square.on.square") }
        }
    }

    @ViewBuilder private func badge(_ text: String, _ symbol: String) -> some View {
        if compact {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .help(text)
        } else {
            Label(text, systemImage: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 7).padding(.vertical, 3.5)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
        }
    }
}

/// One row in the Compact List layout.
struct PreviewCompactRow: View {
    let entry: PreviewEntry
    let appIcon: NSImage?
    let isHovered: Bool
    let isDimmed: Bool
    let width: CGFloat
    let metrics: PreviewMetrics
    let settings: PreviewSettings
    let nudge: CGSize
    weak var interaction: PreviewInteraction?

    @ObservedObject private var appearance = Appearance.store
    @State private var dragOffset: CGSize = .zero
    @State private var shake = PreviewShakeTracker()

    var body: some View {
        HStack(spacing: 10) {
            if settings.buttonPlacement == .leading { lights }
            if let appIcon {
                Image(nsImage: appIcon).resizable().interpolation(.high).frame(width: 32, height: 32)
                    .opacity(entry.isMinimized || entry.isAppHidden ? 0.6 : 1)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.appName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Text(entry.title)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if settings.showBadges { PreviewBadges(entry: entry, compact: true) }
            Spacer(minLength: 4)
            if settings.buttonPlacement == .trailing { lights }
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: metrics.compactRowHeight)
        .background(CardBackground(selected: isHovered, hovered: isHovered, cornerRadius: min(metrics.cardRadius, 16)))
        .contentShape(Rectangle())
        .background(PreviewRegionReporter(region: .card(entry.id)))
        .opacity(isDimmed ? appearance.value.unselectedOpacity : 1)
        .offset(x: dragOffset.width + nudge.width, y: dragOffset.height + nudge.height)
        .onTapGesture { interaction?.focus(entry.id) }
        .simultaneousGesture(
            DragGesture(minimumDistance: 4)
                .onChanged { v in
                    guard settings.shakeToFocus else { return }
                    dragOffset = CGSize(width: v.translation.width * 0.22, height: v.translation.height * 0.22)
                    if shake.feed(v.translation, time: v.time.timeIntervalSinceReferenceDate) { interaction?.shake(entry.id) }
                }
                .onEnded { _ in
                    shake.reset()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { dragOffset = .zero }
                }
        )
    }

    @ViewBuilder private var lights: some View {
        if settings.anyCardButton && (settings.buttonVisibility == .always || isHovered) {
            PreviewTrafficLights(entry: entry, settings: settings, interaction: interaction, size: 12)
                .fixedSize()
                .transition(.opacity)
        }
    }
}

/// Header: app icon, name, window count, and the configurable app-wide actions.
struct PreviewHeaderView: View {
    @ObservedObject var model: PreviewPanelModel
    let settings: PreviewSettings

    var body: some View {
        HStack(spacing: 8) {
            if let icon = model.appIcon {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 22, height: 22)
            }
            Text(model.appName)
                .font(.system(size: 14.5, weight: .semibold))
                .lineLimit(1)
            if settings.showWindowCount && model.entries.count > 1 {
                Text("\(model.entries.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            Spacer(minLength: 8)
            if !model.entries.isEmpty {
                if settings.headerMinimizeAll {
                    PreviewHeaderButton(symbol: "minus", help: "Minimize All") { model.interaction?.headerAction(.minimizeAll) }
                }
                if settings.headerCloseAll {
                    PreviewHeaderButton(symbol: "xmark", help: "Close All Windows") { model.interaction?.headerAction(.closeAll) }
                }
            }
            if settings.headerQuit {
                PreviewHeaderButton(symbol: "power", help: "Quit \(model.appName)") { model.interaction?.headerAction(.quit) }
            }
        }
        .padding(.horizontal, 4)
        .background(PreviewRegionReporter(region: .header))
    }
}

struct PreviewHeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.16 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
        .onHover { hovering = $0 }
    }
}

/// Capsule button that looks the same whether or not the panel is key.
struct PreviewPillButtonStyle: ButtonStyle {
    var prominent = false
    @ObservedObject private var appearance = Appearance.store

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(Capsule().fill(prominent ? appearance.value.highlightColor : Color.primary.opacity(0.1)))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

/// Shown for running apps without any windows.
struct PreviewEmptyState: View {
    @ObservedObject var model: PreviewPanelModel

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "macwindow.badge.plus")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(.secondary)
            Text("No open windows")
                .font(.system(size: 13.5, weight: .semibold))
            Text("\(model.appName) is running without windows.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 8) {
                Button("New Window") { model.interaction?.openNewWindow() }
                    .buttonStyle(PreviewPillButtonStyle(prominent: true))
                Button("Open") { model.interaction?.activateApp() }
                    .buttonStyle(PreviewPillButtonStyle())
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}
