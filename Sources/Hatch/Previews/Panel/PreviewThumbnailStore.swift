import AppKit
import Combine

/// Window images for the open preview panel. Shows Thumbnailer's cached image instantly, then
/// swaps in a fresh capture, and keeps capturing on-screen windows while the panel is visible.
@MainActor
final class PreviewThumbnailStore: ObservableObject {
    @Published private(set) var images: [CGWindowID: CGImage] = [:]

    private var entries: [PreviewEntry] = []
    private var timer: Timer?
    private var refreshing: Set<CGWindowID> = []
    /// Called after a fresh capture lands (used by the expanded preview).
    var onUpdate: ((CGWindowID, CGImage) -> Void)?

    /// Replace the set of windows. Keeps images for windows that are still listed.
    func load(_ entries: [PreviewEntry]) {
        self.entries = entries
        let ids = Set(entries.map(\.id))
        var next = images.filter { ids.contains($0.key) }
        for e in entries where next[e.id] == nil {
            if let cached = Thumbnailer.shared.cached(e.id) { next[e.id] = cached }
        }
        if next.count != images.count || next.contains(where: { images[$0.key] !== $0.value }) {
            images = next
        }
        Thumbnailer.shared.prefetch(entries.filter(\.isCapturable).map(\.id))
        for e in entries { fetch(e.id, maxAge: 1.0) }
    }

    /// Used by the settings mock.
    func setStatic(_ images: [CGWindowID: CGImage]) {
        self.images = images
    }

    func startRefreshing(interval: TimeInterval) {
        stopRefreshing()
        let busy = entries.count > 12 ? 2.0 : 1.0
        let t = Timer(timeInterval: max(0.3, interval * busy), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVisible(maxAge: interval * 0.8) }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopRefreshing() {
        timer?.invalidate()
        timer = nil
    }

    func clear() {
        stopRefreshing()
        entries = []
        if !images.isEmpty { images = [:] }
    }

    func refresh(_ id: CGWindowID) { fetch(id, maxAge: 0.2) }

    private func refreshVisible(maxAge: TimeInterval) {
        for e in entries where e.isCapturable { fetch(e.id, maxAge: maxAge) }
    }

    private func fetch(_ id: CGWindowID, maxAge: TimeInterval) {
        guard !refreshing.contains(id) else { return }
        refreshing.insert(id)
        Task { [weak self] in
            let image = await Thumbnailer.shared.image(for: id, maxAge: maxAge)
            guard let self else { return }
            self.refreshing.remove(id)
            guard let image, self.entries.contains(where: { $0.id == id }) else { return }
            if self.images[id] !== image {
                self.images[id] = image
                self.onUpdate?(id, image)
            }
        }
    }
}
