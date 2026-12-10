import AppKit
import SwiftUI

@MainActor
final class PreviewExpandedModel: ObservableObject {
    @Published var title = ""
    @Published var appIcon: NSImage?
    @Published var image: CGImage?
    @Published var aspect: CGFloat = 1.6
    @Published var imageSize: CGSize = .zero
}

/// "Expand on hover": a large, click-through preview of one window, placed in the free part of
/// the screen next to the preview panel.
@MainActor
final class PreviewExpandedController {
    private var panel: HatchPanel?
    private let model = PreviewExpandedModel()
    private(set) var windowID: CGWindowID?
    private var captureTask: Task<Void, Never>?

    var isVisible: Bool { windowID != nil }

    private static let titleHeight: CGFloat = 30
    private static let padding: CGFloat = 12

    func show(entry: PreviewEntry, windowFrame: CGRect, image: CGImage?, icon: NSImage?,
              avoiding visual: CGRect, edge: ScreenEdge, screen: NSScreen?, level: NSWindow.Level) {
        guard let screen = screen ?? NSScreen.main else { return }
        windowID = entry.id
        model.title = entry.title
        model.appIcon = icon
        model.image = image
        model.aspect = entry.aspect

        let region = Self.freeRegion(avoiding: visual, edge: edge, screen: screen)
        let chrome = CGSize(width: Self.padding * 2, height: Self.padding * 2 + Self.titleHeight)
        let box = CGSize(width: max(120, region.width - chrome.width - 24), height: max(90, region.height - chrome.height - 24))
        var size = CGSize.previewFitting(aspect: entry.aspect, in: box)
        // Never blow a small window up beyond its real size.
        if windowFrame.width > 0, size.width > windowFrame.width {
            size = CGSize.previewFitting(aspect: entry.aspect, in: windowFrame.size)
        }
        model.imageSize = size
        let visualSize = CGSize(width: size.width + chrome.width, height: size.height + chrome.height)
        let inset = PreviewMetrics.shadowInset
        let outer = CGSize(width: visualSize.width + inset * 2, height: visualSize.height + inset * 2)
        let frame = CGRect(x: (region.midX - outer.width / 2).rounded(), y: (region.midY - outer.height / 2).rounded(),
                           width: outer.width, height: outer.height)

        let panel = self.panel ?? makePanel()
        panel.level = NSWindow.Level(rawValue: level.rawValue - 1)
        let wasVisible = panel.isVisible && panel.alphaValue > 0.01
        panel.present(frame: frame)
        if !wasVisible {
            panel.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Appearance.current.reduceMotion ? 0 : 0.16 / max(0.25, Appearance.current.animationSpeed)
                panel.animator().alphaValue = 1
            }
        }

        captureTask?.cancel()
        captureTask = nil
        capturable = entry.isCapturable
        if capturable { startCapture(entry.id) }
    }

    private var capturable = false

    private func startCapture(_ id: CGWindowID) {
        captureTask = Task { [weak self] in
            let img = await PreviewHiResCapture.capture(id)
            guard let self, !Task.isCancelled, self.windowID == id else { return }
            self.captureTask = nil
            if let img { self.model.image = img }
        }
    }

    /// Called when the periodic thumbnail refresh captured this window again: use the image if
    /// nothing sharper is showing, and take a new high-resolution capture so the large preview
    /// stays live too.
    func offer(_ image: CGImage, for id: CGWindowID) {
        guard id == windowID else { return }
        if model.image == nil || (model.image?.width ?? 0) <= image.width { model.image = image }
        if capturable, captureTask == nil { startCapture(id) }
    }

    func hide() {
        captureTask?.cancel()
        captureTask = nil
        guard windowID != nil else { return }
        windowID = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Appearance.current.reduceMotion ? 0 : 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if self?.windowID == nil { panel.orderOut(nil) }
            }
        })
    }

    private func makePanel() -> HatchPanel {
        let p = HatchPanel(level: .popUpMenu)
        p.ignoresMouseEvents = true
        p.setRoot(PreviewExpandedView(model: model))
        panel = p
        return p
    }

    /// The part of the screen not covered by the preview panel, on the side away from the dock.
    static func freeRegion(avoiding visual: CGRect, edge: ScreenEdge, screen: NSScreen) -> CGRect {
        let vf = screen.visibleFrame
        let gap: CGFloat = 10
        var r: CGRect
        switch edge {
        case .bottom: r = CGRect(x: vf.minX, y: visual.maxY + gap, width: vf.width, height: vf.maxY - visual.maxY - gap)
        case .top: r = CGRect(x: vf.minX, y: vf.minY, width: vf.width, height: visual.minY - gap - vf.minY)
        case .left: r = CGRect(x: visual.maxX + gap, y: vf.minY, width: vf.maxX - visual.maxX - gap, height: vf.height)
        case .right: r = CGRect(x: vf.minX, y: vf.minY, width: visual.minX - gap - vf.minX, height: vf.height)
        }
        // Too cramped (the preview panel fills most of the screen): overlap it instead; the
        // expanded preview sits below the panel and ignores the mouse.
        if r.width < 320 || r.height < 220 { r = vf }
        return r
    }
}

private struct PreviewExpandedView: View {
    @ObservedObject var model: PreviewExpandedModel
    @ObservedObject private var appearance = Appearance.store

    var body: some View {
        let radius = appearance.value.roundedPreviewCorners ? max(4, appearance.value.cornerRadius - 10) : 0
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let icon = model.appIcon {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18)
                }
                Text(model.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .frame(height: 30, alignment: .top)
            PreviewThumbnailImage(image: model.image, aspect: model.aspect, box: model.imageSize,
                                  radius: radius, icon: model.appIcon)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HatchBackground())
        .padding(PreviewMetrics.shadowInset)
    }
}

/// Captures one window at a higher resolution than the shared thumbnail size, by temporarily
/// raising Thumbnailer's maximum dimension for this capture only.
@MainActor
enum PreviewHiResCapture {
    private static var active = 0
    private static var savedMax: CGFloat = 0

    static func capture(_ id: CGWindowID) async -> CGImage? {
        let t = Thumbnailer.shared
        if active == 0 { savedMax = t.maxDimension }
        active += 1
        let screenMax = (NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 2000)
        t.maxDimension = max(savedMax, min(screenMax, 3000))
        let image = await t.image(for: id, maxAge: 0)
        active -= 1
        if active == 0 { t.maxDimension = savedMax }
        return image
    }
}
