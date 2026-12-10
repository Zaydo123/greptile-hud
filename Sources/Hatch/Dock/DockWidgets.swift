import AppKit
import SwiftUI

/// A stack of widgets at the leading or trailing end of the dock. Shows one widget at a time;
/// scroll over it (or click the page dots) to page, click to open its expanded view.
struct DockWidgetStackView: View {
    let entry: DockEntry
    let model: DockViewModel
    let size: CGSize

    var body: some View {
        DockWidgetStackContent(entry: entry, size: size, iconSize: model.iconSize, spacing: model.spacing,
                               vertical: model.isVertical, page: model.widgetPages[entry.id] ?? 0,
                               onTap: { instance in model.onWidgetTap?(entry, instance) },
                               onPage: { model.setWidgetPage(entry.id, $0) })
            .equatable()
    }
}

private struct DockWidgetStackContent: View, Equatable {
    let entry: DockEntry
    let size: CGSize
    let iconSize: CGFloat
    let spacing: CGFloat
    let vertical: Bool
    let page: Int
    let onTap: (DockWidgetInstance) -> Void
    let onPage: (Int) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.entry.widgets == b.entry.widgets && a.size == b.size && a.page == b.page && a.vertical == b.vertical
            && a.iconSize == b.iconSize
    }

    var body: some View {
        let widgets = entry.widgets
        let current = widgets.isEmpty ? nil : widgets[min(max(0, page), widgets.count - 1)]
        ZStack {
            if let current {
                DockWidgetTile(instance: current, tileSize: tileSize(current), vertical: vertical)
                    .id(current.id)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96)), removal: .opacity))
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(current) }
            }
            if widgets.count > 1 { dots(count: widgets.count, current: min(page, widgets.count - 1)) }
        }
        .frame(width: size.width, height: size.height)
        .animation(.easeOut(duration: 0.2), value: page)
    }

    private func tileSize(_ w: DockWidgetInstance) -> CGSize {
        let units = w.size.units
        let length = units * iconSize + (units - 1) * spacing
        return vertical ? CGSize(width: iconSize, height: length) : CGSize(width: length, height: iconSize)
    }

    @ViewBuilder private func dots(count: Int, current: Int) -> some View {
        let dotViews = ForEach(0..<count, id: \.self) { i in
            Circle()
                .fill(Color.primary.opacity(i == current ? 0.75 : 0.25))
                .frame(width: 4.5, height: 4.5)
                .contentShape(Rectangle().size(width: 10, height: 10))
                .onTapGesture { onPage(i) }
        }
        if vertical {
            VStack(spacing: 3) { dotViews }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .offset(x: 7)
        } else {
            HStack(spacing: 3) { dotViews }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .offset(y: 7)
        }
    }
}

/// Renders one widget instance via the registry, or a "missing widget" tile.
struct DockWidgetTile: View {
    let instance: DockWidgetInstance
    let tileSize: CGSize
    let vertical: Bool

    var body: some View {
        Group {
            if let descriptor = WidgetRegistry.descriptor(instance.widgetID) {
                descriptor.make(WidgetContext(instanceID: instance.id, size: tileSize, isVertical: vertical, widgetSize: instance.size))
            } else {
                DockMissingWidgetView(size: tileSize)
            }
        }
        .frame(width: tileSize.width, height: tileSize.height)
        .clipShape(RoundedRectangle(cornerRadius: min(tileSize.width, tileSize.height) * 0.22, style: .continuous))
    }
}

struct DockMissingWidgetView: View {
    let size: CGSize
    var body: some View {
        let side = min(size.width, size.height)
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.22, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                .background(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous).fill(Color.primary.opacity(0.05)))
            VStack(spacing: 2) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: side * 0.32))
                if max(size.width, size.height) > side * 1.5 {
                    Text("Missing widget").font(.system(size: max(8, side * 0.15))).lineLimit(1)
                }
            }
            .foregroundStyle(.secondary)
        }
        .help("This widget isn't available. Remove it in Settings › Dock Widgets.")
    }
}

extension DockViewModel {
    func setWidgetPage(_ entryID: String, _ page: Int) {
        guard let entry = entries.first(where: { $0.id == entryID }), !entry.widgets.isEmpty else { return }
        let clamped = min(max(0, page), entry.widgets.count - 1)
        if widgetPages[entryID] != clamped { widgetPages[entryID] = clamped }
    }

    func pageWidgets(_ entryID: String, by delta: Int) {
        guard let entry = entries.first(where: { $0.id == entryID }), entry.widgets.count > 1 else { return }
        let n = entry.widgets.count
        let current = widgetPages[entryID] ?? 0
        setWidgetPage(entryID, (current + delta + n) % n)
    }
}
