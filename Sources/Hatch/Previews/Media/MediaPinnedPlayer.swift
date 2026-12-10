import AppKit
import SwiftUI

/// The Now Playing card popped out into a small floating window that stays until closed.
/// Its position and player are remembered across launches.
@MainActor
final class MediaPinnedPlayer {
    static let shared = MediaPinnedPlayer()

    private var panel: HatchPanel?
    private var session: MediaSession?
    private var scrollMonitor: Any?
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?

    var isOpen: Bool { panel != nil }
    var frame: CGRect? { panel?.frame }

    private init() {}

    private var visualSize: CGSize {
        CGSize(width: PreviewLayoutEngine.mediaWidth,
               height: PreviewLayoutEngine.mediaHeight(lyrics: PreviewStores.media.value.lyricsEnabled))
    }

    /// Re-opens the pinned player from the last session.
    func restore() {
        guard let id = PreviewStores.media.value.pinnedBundleID, let kind = MediaPlayerKind(rawValue: id) else { return }
        open(kind, near: nil)
    }

    func pin(_ player: MediaPlayerKind, near rect: CGRect?) {
        PreviewStores.media.value.pinnedBundleID = player.bundleID
        open(player, near: rect)
    }

    func close() {
        PreviewStores.media.value.pinnedBundleID = nil
        teardown()
    }

    func stop() { teardown() }

    func settingsChanged() {
        guard let panel else { return }
        var frame = panel.frame
        let inset = PreviewMetrics.shadowInset
        let height = visualSize.height + inset * 2
        frame.origin.y += frame.height - height  // keep the top edge in place
        frame.size.height = height
        panel.setFrame(frame, display: true)
        session?.settingsChanged()
    }

    private func open(_ player: MediaPlayerKind, near rect: CGRect?) {
        if let session, session.player == player, let panel {
            panel.orderFrontRegardless()
            return
        }
        teardown()
        let session = MediaSession(player: player)
        self.session = session
        let panel = HatchPanel(level: .floating)
        panel.setRoot(MediaPinnedView(session: session,
                                      onClose: { [weak self] in self?.close() },
                                      onDragChanged: { [weak self] in self?.dragChanged() },
                                      onDragEnded: { [weak self] in self?.dragEnded() }))
        self.panel = panel
        panel.present(frame: initialFrame(near: rect))
        session.start()
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.panel, PreviewStores.media.value.scrollChangesVolume else { return false }
                self.session?.scrollVolume(event)
                return true
            }
            return handled ? nil : event
        }
    }

    private func teardown() {
        session?.stop()
        session = nil
        panel?.dismiss()
        panel = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }

    private func initialFrame(near rect: CGRect?) -> CGRect {
        let inset = PreviewMetrics.shadowInset
        let size = CGSize(width: visualSize.width + inset * 2, height: visualSize.height + inset * 2)
        if let saved = PreviewStores.media.value.pinnedOrigin, saved.count == 2 {
            let origin = CGPoint(x: saved[0], y: saved[1])
            let frame = CGRect(origin: origin, size: size)
            // Only reuse the saved spot if it is still (mostly) on a connected display.
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(frame).area > frame.area * 0.5 }) {
                return frame
            }
        }
        if let rect {
            let screen = NSScreen.containing(cocoaPoint: rect.center) ?? NSScreen.main
            let vf = screen?.visibleFrame ?? .zero
            let x = min(max(rect.midX - size.width / 2, vf.minX + 10), vf.maxX - size.width - 10)
            let y = min(max(rect.maxY + 12, vf.minY + 10), vf.maxY - size.height - 10)
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        let vf = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGRect(x: vf.maxX - size.width - 16, y: vf.maxY - size.height - 16, width: size.width, height: size.height)
    }

    // MARK: Dragging (by the card background)

    private func dragChanged() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        if dragStart == nil { dragStart = (mouse, panel.frame.origin) }
        guard let start = dragStart else { return }
        panel.setFrameOrigin(CGPoint(x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y))
    }

    private func dragEnded() {
        dragStart = nil
        guard let panel else { return }
        PreviewStores.media.value.pinnedOrigin = [Double(panel.frame.origin.x), Double(panel.frame.origin.y)]
    }
}

private struct MediaPinnedView: View {
    @ObservedObject var session: MediaSession
    let onClose: () -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void

    var body: some View {
        MediaCardView(session: session, style: .pinned, onClose: onClose)
            .background(HatchBackground(cornerRadius: 18))
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { _ in onDragChanged() }
                    .onEnded { _ in onDragEnded() }
            )
            .padding(PreviewMetrics.shadowInset)
    }
}
