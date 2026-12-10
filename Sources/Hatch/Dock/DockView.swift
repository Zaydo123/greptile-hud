import AppKit
import SwiftUI

/// The SwiftUI drawing of one dock. All geometry comes from `DockViewModel.frame`; this view
/// only places things, so magnification runs at display refresh rate without SwiftUI layout work.
struct DockRootView: View {
    @ObservedObject var model: DockViewModel
    @ObservedObject private var appearance = Appearance.store

    var body: some View {
        let f = model.frame
        ZStack(alignment: .topLeading) {
            Color.clear
            background(f)
            ForEach(Array(model.entries.enumerated()), id: \.element.id) { i, entry in
                if i < f.rects.count, !f.rects[i].isNull {
                    let r = f.rects[i]
                    DockEntryView(entry: entry, size: r.size, model: model,
                                  isDropTarget: f.dropTarget == i, isPressed: f.pressed == i)
                        .position(x: r.midX, y: r.midY)
                    if model.settings.indicator == .dot, entry.isRunning, i < f.indicators.count {
                        let dot = max(3.5, model.iconSize * 0.075)
                        DockIndicatorDot(active: entry.isFrontmost, size: dot)
                            .position(f.indicators[i])
                    }
                }
            }
            label(f)
        }
        .frame(width: model.viewSize.width, height: model.viewSize.height, alignment: .topLeading)
        .environment(\.colorScheme, resolvedScheme)
    }

    private var resolvedScheme: ColorScheme {
        if let s = appearance.value.theme.colorScheme { return s }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark ? .dark : .light
    }

    @ViewBuilder private func background(_ f: DockFrame) -> some View {
        let r = f.background
        if r.width > 0, r.height > 0 {
            if model.settings.layout == .edgeToEdge {
                HatchBackground(cornerRadius: 0)
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
            } else {
                let radius = min(CGFloat(appearance.value.cornerRadius) * model.thickness / 72, model.thickness / 2)
                HatchBackground(cornerRadius: max(6, radius))
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
            }
        }
    }

    @ViewBuilder private func label(_ f: DockFrame) -> some View {
        if model.showLabel, let h = f.hovered, h < model.entries.count, h < f.rects.count {
            let r = f.rects[h]
            let text = model.entries[h].title
            let x = min(max(r.midX, 110), model.viewSize.width - 110)
            if !text.isEmpty {
                switch model.edge {
                case .bottom:
                    DockHoverLabel(text: text)
                        .frame(width: 400, height: 30)
                        .position(x: x, y: r.minY - 22)
                case .top:
                    DockHoverLabel(text: text)
                        .frame(width: 400, height: 30)
                        .position(x: x, y: r.maxY + 22)
                case .left:
                    DockHoverLabel(text: text)
                        .frame(width: 200, height: 30, alignment: .leading)
                        .position(x: r.maxX + 10 + 100, y: r.midY)
                case .right:
                    DockHoverLabel(text: text)
                        .frame(width: 200, height: 30, alignment: .trailing)
                        .position(x: r.minX - 10 - 100, y: r.midY)
                }
            }
        }
    }
}

/// A brief "poof" cloud shown where an item was dragged off the dock.
@MainActor
enum DockPoof {
    private static var panels: [HatchPanel] = []

    static func show(at screenPoint: CGPoint, size: CGFloat = 64) {
        guard !Appearance.current.reduceMotion else { return }
        let panel = HatchPanel(level: .popUpMenu)
        panel.ignoresMouseEvents = true
        let side = size * 1.8
        panel.setRoot(DockPoofView(side: side))
        panel.present(frame: CGRect(x: screenPoint.x - side / 2, y: screenPoint.y - side / 2, width: side, height: side))
        panels.append(panel)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            panel.dismiss()
            panels.removeAll { $0 === panel }
        }
    }
}

private struct DockPoofView: View {
    let side: CGFloat
    @State private var go = false

    var body: some View {
        ZStack {
            ForEach(0..<7, id: \.self) { i in
                let angle = Double(i) / 7 * 2 * .pi
                Circle()
                    .fill(Color.white.opacity(0.9))
                    .overlay(Circle().strokeBorder(Color.gray.opacity(0.35), lineWidth: 1))
                    .frame(width: side * 0.3, height: side * 0.3)
                    .scaleEffect(go ? 1.3 : 0.4)
                    .offset(x: go ? cos(angle) * side * 0.3 : 0, y: go ? sin(angle) * side * 0.3 : 0)
            }
            Circle().fill(Color.white.opacity(0.95)).frame(width: side * 0.4, height: side * 0.4)
                .scaleEffect(go ? 1.2 : 0.5)
        }
        .opacity(go ? 0 : 1)
        .shadow(color: .black.opacity(0.2), radius: 3)
        .frame(width: side, height: side)
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { go = true } }
    }
}
