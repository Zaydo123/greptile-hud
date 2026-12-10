import AppKit
import SwiftUI

/// Root of the preview panel window: background + whichever content is showing.
struct PreviewRootView: View {
    @ObservedObject var model: PreviewPanelModel
    @ObservedObject private var appearance = Appearance.store

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: model.layout.metrics.panelRadius, style: .continuous)
        Group {
            switch model.content {
            case .windows:
                PreviewWindowsPanel(model: model, thumbnails: model.thumbnails, layout: model.layout)
            case .folder:
                if let folder = model.folder {
                    FolderPopView(model: folder)
                }
            case .none:
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { if model.content != .none { HatchBackground() } }
        .clipShape(shape)
        .padding(PreviewMetrics.shadowInset)
        .coordinateSpace(name: PreviewMetrics.rootSpace)
        .onPreferenceChange(PreviewRegionsKey.self) { regions in
            MainActor.assumeIsolated { model.regions = regions }
        }
    }
}

/// Header, optional media card and the window cards.
struct PreviewWindowsPanel: View {
    @ObservedObject var model: PreviewPanelModel
    @ObservedObject var thumbnails: PreviewThumbnailStore
    let layout: PreviewLayoutResult
    @ObservedObject private var store = PreviewStores.previews
    @ObservedObject private var appearance = Appearance.store

    var body: some View {
        let m = layout.metrics
        let settings = store.value
        VStack(spacing: m.sectionGap) {
            PreviewHeaderView(model: model, settings: settings)
                .frame(height: m.headerHeight)
            if let size = layout.media, layout.mediaPlacement != .below || layout.mode == .mediaOnly {
                mediaCard(size)
            }
            switch layout.mode {
            case .empty:
                PreviewEmptyState(model: model)
                    .frame(width: layout.viewport.width, height: layout.viewport.height)
                    .transition(.opacity)
            case .thumbnails, .large, .compact:
                cards(settings: settings, metrics: m)
                    .frame(width: layout.viewport.width, height: layout.viewport.height)
                    .background(PreviewRegionReporter(region: .viewport))
            case .mediaOnly:
                EmptyView()
            }
            if let size = layout.media, layout.mediaPlacement == .below, layout.mode != .mediaOnly {
                mediaCard(size)
            }
        }
        .padding(m.padding)
        .animation(appearance.value.animation(), value: layout)
        .animation(appearance.value.animation(.easeOut(duration: 0.12)), value: model.hoveredID)
        .animation(appearance.value.animation(.spring(response: 0.18, dampingFraction: 0.5)), value: model.nudge)
    }

    @ViewBuilder private func mediaCard(_ size: CGSize) -> some View {
        if let session = model.media {
            MediaCardView(session: session, style: .embedded, onPin: { model.interaction?.pinMedia() })
                .frame(width: size.width, height: size.height)
                .background(PreviewRegionReporter(region: .media))
                .transition(.opacity)
        }
    }

    @ViewBuilder private func cards(settings: PreviewSettings, metrics m: PreviewMetrics) -> some View {
        let byID = Dictionary(model.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let grid = cardGrid(byID: byID, settings: settings, metrics: m)
        if layout.scrolls {
            ScrollView(layout.vertical ? .horizontal : .vertical, showsIndicators: true) { grid }
        } else {
            grid
        }
    }

    @ViewBuilder private func cardGrid(byID: [CGWindowID: PreviewEntry], settings: PreviewSettings, metrics m: PreviewMetrics) -> some View {
        if layout.mode == .compact {
            VStack(spacing: m.compactSpacing) {
                ForEach(layout.lines.flatMap { $0 }, id: \.self) { id in
                    if let entry = byID[id] {
                        PreviewCompactRow(entry: entry, appIcon: model.appIcon,
                                          isHovered: model.hoveredID == id,
                                          isDimmed: model.hoveredID != nil && model.hoveredID != id,
                                          width: layout.cardsSize.width, metrics: m, settings: settings,
                                          nudge: nudge(for: id), interaction: model.interaction)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
            }
        } else if layout.vertical {
            HStack(alignment: .center, spacing: m.spacing) {
                ForEach(Array(layout.lines.enumerated()), id: \.offset) { _, line in
                    VStack(spacing: m.spacing) {
                        ForEach(line, id: \.self) { id in card(id, byID: byID, settings: settings, metrics: m) }
                    }
                }
            }
        } else {
            VStack(spacing: m.spacing) {
                ForEach(Array(layout.lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .center, spacing: m.spacing) {
                        ForEach(line, id: \.self) { id in card(id, byID: byID, settings: settings, metrics: m) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func card(_ id: CGWindowID, byID: [CGWindowID: PreviewEntry], settings: PreviewSettings, metrics m: PreviewMetrics) -> some View {
        if let entry = byID[id], let size = layout.imageSizes[id] {
            PreviewWindowCard(entry: entry, imageSize: size, image: thumbnails.images[id], appIcon: model.appIcon,
                              isHovered: model.hoveredID == id,
                              isDimmed: model.hoveredID != nil && model.hoveredID != id,
                              large: layout.mode == .large, metrics: m, settings: settings,
                              nudge: nudge(for: id), interaction: model.interaction)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
        }
    }

    private func nudge(for id: CGWindowID) -> CGSize {
        model.nudge?.id == id ? model.nudge!.offset : .zero
    }
}
