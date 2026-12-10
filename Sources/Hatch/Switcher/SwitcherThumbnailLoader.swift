import AppKit

/// Refreshes thumbnails for a panel a few at a time (nearest the selection first) and
/// publishes each one to the model as it arrives. Cached images are shown immediately by the
/// model, so the panel opens instantly and sharpens up as fresh captures land.
@MainActor
final class SwitcherThumbnailLoader {
    private weak var model: SwitcherModel?
    private var queue: [CGWindowID] = []
    private var running = 0
    private var generation = 0
    private let maxConcurrent = 4

    init(model: SwitcherModel) { self.model = model }

    func load(_ ids: [CGWindowID]) {
        generation += 1
        queue = Permissions.hasScreenRecording ? ids : []
        pump()
    }

    /// Items ordered by distance from the selection, skipping windows that can't be captured
    /// (minimized, hidden or on another Space keep their last cached image).
    func load(items: [SwitcherItem], around selection: Int) {
        let ids = items.enumerated()
            .filter { $0.element.window.isOnScreen && !$0.element.window.isMinimized }
            .sorted { abs($0.offset - selection) < abs($1.offset - selection) }
            .map(\.element.id)
        load(ids)
    }

    func cancel() {
        generation += 1
        queue.removeAll()
    }

    private func pump() {
        while running < maxConcurrent, !queue.isEmpty {
            let id = queue.removeFirst()
            let gen = generation
            running += 1
            Task { [weak self] in
                let image = await Thumbnailer.shared.image(for: id, maxAge: 0.5)
                guard let self else { return }
                self.running -= 1
                if let image, gen == self.generation, let model = self.model, model.images[id] !== image {
                    model.images[id] = image
                }
                self.pump()
            }
        }
    }
}
