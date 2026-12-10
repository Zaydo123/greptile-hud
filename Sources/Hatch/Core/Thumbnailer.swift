import AppKit
import ScreenCaptureKit

/// Window snapshots via ScreenCaptureKit. Images live only in memory and are never written
/// to disk. The last good image per window is cached so minimized windows and windows on
/// other Spaces still show their most recent appearance.
@MainActor
final class Thumbnailer {
    static let shared = Thumbnailer()

    private var cache: [CGWindowID: (image: CGImage, date: Date)] = [:]
    private var scWindows: [CGWindowID: SCWindow] = [:]
    private var scWindowsDate = Date.distantPast
    private var inFlight: [CGWindowID: Task<CGImage?, Never>] = [:]

    /// Maximum pixel dimension of captured images; previews scale down from here.
    var maxDimension: CGFloat = 900

    private init() {}

    func cached(_ id: CGWindowID) -> CGImage? { cache[id]?.image }

    /// Returns a fresh capture when possible, otherwise the cached image.
    func image(for id: CGWindowID, maxAge: TimeInterval = 0.5) async -> CGImage? {
        if let c = cache[id], Date().timeIntervalSince(c.date) < maxAge { return c.image }
        if let task = inFlight[id] { return await task.value }
        let task = Task<CGImage?, Never> { [weak self] in
            guard let self else { return nil }
            let img = await self.capture(id)
            return img
        }
        inFlight[id] = task
        let img = await task.value
        inFlight[id] = nil
        if let img { cache[id] = (img, Date()) }
        return img ?? cache[id]?.image
    }

    /// Captures a batch concurrently (used when a preview panel opens).
    func prefetch(_ ids: [CGWindowID]) {
        for id in ids { Task { _ = await image(for: id, maxAge: 1.0) } }
    }

    func forget(_ id: CGWindowID) { cache[id] = nil }

    func purge(keeping ids: Set<CGWindowID>) {
        cache = cache.filter { ids.contains($0.key) }
    }

    private func refreshShareableContent(force: Bool = false) async {
        guard force || Date().timeIntervalSince(scWindowsDate) > 1.0 else { return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            scWindows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            scWindowsDate = Date()
        } catch {
            Log.windows.error("SCShareableContent failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func capture(_ id: CGWindowID) async -> CGImage? {
        guard Permissions.hasScreenRecording else { return nil }
        guard #available(macOS 14.0, *) else { return Self.legacyCapture(id, maxDimension: maxDimension) }
        await refreshShareableContent()
        if scWindows[id] == nil { await refreshShareableContent(force: true) }
        guard let window = scWindows[id] else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let w = window.frame.width * scale, h = window.frame.height * scale
        let fit = min(1, maxDimension / max(w, h, 1))
        config.width = max(1, Int(w * fit))
        config.height = max(1, Int(h * fit))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = false
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }

    /// macOS 13 has no SCScreenshotManager; fall back to the window-server snapshot API.
    @available(macOS, deprecated: 14.0)
    private static func legacyCapture(_ id: CGWindowID, maxDimension: CGFloat) -> CGImage? {
        CGWindowListCreateImage(.null, .optionIncludingWindow, id, [.boundsIgnoreFraming, .nominalResolution])
    }
}
