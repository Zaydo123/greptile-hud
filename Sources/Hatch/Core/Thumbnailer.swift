import AppKit
import ScreenCaptureKit

/// Window snapshots via ScreenCaptureKit. Images live only in memory and are never written
/// to disk. The last good image per window is cached so minimized windows and windows on
/// other Spaces still show their most recent appearance.
@MainActor
final class Thumbnailer {
    static let shared = Thumbnailer()

    private var cache: [CGWindowID: (image: CGImage, date: Date)] = [:]
    /// Decoded bytes held by `cache`; the oldest captures are dropped past `maxCacheBytes`.
    private var cacheBytes = 0
    private let maxCacheBytes = 96 * 1024 * 1024
    /// Bumped by `clear()` so captures that finish afterwards are discarded, not cached.
    private var epoch = 0
    private var scWindows: [CGWindowID: SCWindow] = [:]
    private var scWindowsDate = Date.distantPast
    private var inFlight: [CGWindowID: Task<CGImage?, Never>] = [:]

    /// Maximum pixel dimension of captured images; previews scale down from here.
    var maxDimension: CGFloat = 900

    /// False while Hatch is off: no capture starts and nothing is cached.
    var isEnabled = false

    private init() {}

    func cached(_ id: CGWindowID) -> CGImage? { cache[id]?.image }

    /// Returns a fresh capture when possible, otherwise the cached image.
    func image(for id: CGWindowID, maxAge: TimeInterval = 0.5) async -> CGImage? {
        guard isEnabled else { return nil }
        if let c = cache[id], Date().timeIntervalSince(c.date) < maxAge { return c.image }
        let started = epoch
        if let task = inFlight[id] {
            let img = await task.value
            return started == epoch ? img : nil
        }
        let task = Task<CGImage?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.capture(id, epoch: started)
        }
        inFlight[id] = task
        let img = await task.value
        guard started == epoch else { return nil }  // Hatch was switched off meanwhile
        inFlight[id] = nil
        if let img { store(img, for: id) }
        return img ?? cache[id]?.image
    }

    private func store(_ img: CGImage, for id: CGWindowID) {
        if let old = cache[id] { cacheBytes -= Self.cost(old.image) }
        cache[id] = (img, Date())
        cacheBytes += Self.cost(img)
        guard cacheBytes > maxCacheBytes else { return }
        for (oldID, entry) in cache.sorted(by: { $0.value.date < $1.value.date }) where oldID != id {
            cache[oldID] = nil
            cacheBytes -= Self.cost(entry.image)
            if cacheBytes <= maxCacheBytes * 3 / 4 { break }
        }
    }

    private static func cost(_ img: CGImage) -> Int { img.bytesPerRow * img.height }

    /// Drops every image and pending capture (Hatch switched off).
    func clear() {
        isEnabled = false
        epoch += 1
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        cache.removeAll()
        cacheBytes = 0
        scWindows.removeAll()
        scWindowsDate = .distantPast
    }

    /// Captures a batch concurrently (used when a preview panel opens).
    func prefetch(_ ids: [CGWindowID]) {
        let started = epoch
        for id in ids {
            Task {
                guard self.epoch == started else { return }  // queued before Hatch was switched off
                _ = await self.image(for: id, maxAge: 1.0)
            }
        }
    }

    func forget(_ id: CGWindowID) {
        if let old = cache.removeValue(forKey: id) { cacheBytes -= Self.cost(old.image) }
    }

    func purge(keeping ids: Set<CGWindowID>) {
        for id in Array(cache.keys) where !ids.contains(id) { forget(id) }
    }

    private func refreshShareableContent(force: Bool = false) async {
        guard force || Date().timeIntervalSince(scWindowsDate) > 1.0 else { return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard isEnabled else { return }
            scWindows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            scWindowsDate = Date()
        } catch {
            Log.windows.error("SCShareableContent failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func capture(_ id: CGWindowID, epoch started: Int) async -> CGImage? {
        guard isEnabled, epoch == started, Permissions.hasScreenRecording else { return nil }
        guard #available(macOS 14.0, *) else {
            let maxDimension = maxDimension
            return await Task.detached(priority: .userInitiated) { Self.legacyCapture(id, maxDimension: maxDimension) }.value
        }
        await refreshShareableContent()
        if scWindows[id] == nil { await refreshShareableContent(force: true) }
        guard epoch == started, let window = scWindows[id] else { return nil }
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
    /// Runs off the main thread; downsamples to `maxDimension` like the ScreenCaptureKit path.
    @available(macOS, deprecated: 14.0)
    nonisolated private static func legacyCapture(_ id: CGWindowID, maxDimension: CGFloat) -> CGImage? {
        guard let full = CGWindowListCreateImage(.null, .optionIncludingWindow, id, [.boundsIgnoreFraming, .nominalResolution])
        else { return nil }
        let w = CGFloat(full.width), h = CGFloat(full.height)
        let fit = min(1, maxDimension / max(w, h, 1))
        guard fit < 1 else { return full }
        let tw = max(1, Int(w * fit)), th = max(1, Int(h * fit))
        guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return full }
        ctx.interpolationQuality = .high
        ctx.draw(full, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage() ?? full
    }
}
