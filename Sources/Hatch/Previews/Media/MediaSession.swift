import AppKit
import Combine

/// Live Now Playing state for one player, polled while something displays it.
@MainActor
final class MediaSession: ObservableObject {
    let player: MediaPlayerKind
    @Published private(set) var nowPlaying: MediaNowPlaying?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var lyrics: MediaLyricsState = .off
    @Published private(set) var accessDenied = false
    @Published private(set) var isRunning = false

    private var timer: Timer?
    private var fetching = false
    private var artworkKey: String?
    private var lyricsKey: String?
    /// Network/AppleScript lookups in flight; cancelled by `stop()`.
    private var artworkTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var pendingVolume: Int?
    private var volumeInFlight = false
    /// Ignore poll results briefly after a local change so the UI doesn't jump back.
    private var holdUntil = Date.distantPast
    private var scrollAccumulator: CGFloat = 0

    private static var spotifyArtworkCache: [String: NSImage] = [:]

    init(player: MediaPlayerKind) {
        self.player = player
        isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty
    }

    var appIcon: NSImage? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).first { return app.icon }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }


    // MARK: Polling

    func start(interval: TimeInterval = 1.0) {
        refresh()
        guard timer == nil else { return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        artworkTask?.cancel()
        artworkTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        artworkKey = nil
        lyricsKey = nil
    }

    func refresh() {
        guard !fetching else { return }
        isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty
        guard isRunning else {
            if nowPlaying != nil { nowPlaying = nil }
            return
        }
        fetching = true
        Task { [weak self, player] in
            let result = await MediaPlayerBridge.shared.fetch(player)
            guard let self else { return }
            self.fetching = false
            guard self.timer != nil else { return }  // stopped meanwhile: no artwork/lyrics lookups
            self.apply(result)
        }
    }

    private func apply(_ result: MediaFetchResult) {
        switch result {
        case .playing(var np):
            accessDenied = false
            if Date() < holdUntil, let current = nowPlaying, current.trackKey == np.trackKey {
                np.isPlaying = current.isPlaying
                np.volume = current.volume
            }
            nowPlaying = np
            loadArtworkIfNeeded(np)
            loadLyricsIfNeeded(np)
        case .idle, .notRunning:
            if nowPlaying != nil { nowPlaying = nil }
        case .denied:
            accessDenied = true
            if nowPlaying != nil { nowPlaying = nil }
        case .failed:
            break
        }
    }

    func settingsChanged() {
        lyricsKey = nil
        artworkKey = nil
        if let np = nowPlaying {
            loadArtworkIfNeeded(np)
            loadLyricsIfNeeded(np)
        }
    }

    /// Playback position now, extrapolated from the last poll.
    func position(at date: Date) -> Double {
        guard let np = nowPlaying else { return 0 }
        let p = np.position + (np.isPlaying ? date.timeIntervalSince(np.fetchedAt) : 0)
        return np.duration > 0 ? min(p, np.duration) : p
    }

    // MARK: Artwork & lyrics

    private func loadArtworkIfNeeded(_ np: MediaNowPlaying) {
        let settings = PreviewStores.media.value
        let key = np.trackKey + (settings.onlineArtwork ? "+online" : "")
        guard key != artworkKey else { return }
        artworkKey = key
        guard settings.showArtwork else { artwork = nil; return }
        switch player {
        case .music:
            artworkTask?.cancel()
            artworkTask = Task { [weak self] in
                let data = await MediaPlayerBridge.shared.musicArtwork()
                guard !Task.isCancelled else { return }
                guard let self, self.artworkKey == key else { return }
                self.artwork = data.flatMap { NSImage(data: $0) }
            }
        case .spotify:
            // Spotify only exposes a CDN URL; fetching it is a network request, so it's opt-in.
            guard settings.onlineArtwork, let urlString = np.artworkURL, let url = URL(string: urlString),
                  url.scheme == "https" else { artwork = nil; return }
            if let cached = Self.spotifyArtworkCache[urlString] { artwork = cached; return }
            artwork = nil
            artworkTask?.cancel()
            artworkTask = Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled,
                      let image = NSImage(data: data) else { return }
                if Self.spotifyArtworkCache.count > 30 { Self.spotifyArtworkCache.removeAll() }
                Self.spotifyArtworkCache[urlString] = image
                guard let self, self.artworkKey == key else { return }
                self.artwork = image
            }
        }
    }

    private func loadLyricsIfNeeded(_ np: MediaNowPlaying) {
        guard PreviewStores.media.value.lyricsEnabled else {
            lyricsKey = nil
            if lyrics != .off { lyrics = .off }
            return
        }
        let key = np.trackKey
        guard key != lyricsKey else { return }
        lyricsKey = key
        lyrics = .loading
        lyricsTask?.cancel()
        lyricsTask = Task { [weak self] in
            let lines = await MediaLyricsService.lyrics(for: np)
            guard !Task.isCancelled else { return }
            guard let self, self.lyricsKey == key else { return }
            self.lyrics = lines.map { .lines($0) } ?? .unavailable
        }
    }

    // MARK: Commands

    func playPause() {
        guard var np = nowPlaying else { return }
        np.position = position(at: Date())
        np.fetchedAt = Date()
        np.isPlaying.toggle()
        nowPlaying = np
        holdUntil = Date().addingTimeInterval(1.2)
        send(.playPause)
    }

    func next() { send(.next, refreshAfter: 0.35) }
    func previous() { send(.previous, refreshAfter: 0.35) }

    func seek(to seconds: Double) {
        guard var np = nowPlaying else { return }
        np.position = seconds
        np.fetchedAt = Date()
        nowPlaying = np
        holdUntil = Date().addingTimeInterval(1.0)
        send(.seek(seconds))
    }

    /// Sets the volume (0…100), coalescing rapid changes into at most one script in flight.
    func setVolume(_ value: Double) {
        let v = Int(min(100, max(0, value)).rounded())
        if var np = nowPlaying, Int(np.volume) != v {
            np.volume = Double(v)
            nowPlaying = np
        }
        holdUntil = Date().addingTimeInterval(1.2)
        pendingVolume = v
        flushVolume()
    }

    func scrollVolume(_ event: NSEvent) {
        guard let np = nowPlaying else { return }
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        if event.hasPreciseScrollingDeltas {
            scrollAccumulator += event.scrollingDeltaY * sign * 0.35
        } else {
            scrollAccumulator += event.scrollingDeltaY * sign * 4
        }
        let step = scrollAccumulator.rounded(.towardZero)
        guard step != 0 else { return }
        scrollAccumulator -= step
        setVolume(np.volume + Double(step))
    }

    private func flushVolume() {
        guard !volumeInFlight, let v = pendingVolume else { return }
        pendingVolume = nil
        volumeInFlight = true
        Task { [weak self, player] in
            await MediaPlayerBridge.shared.perform(player, .volume(v))
            guard let self else { return }
            self.volumeInFlight = false
            self.flushVolume()
        }
    }

    private func send(_ command: MediaCommand, refreshAfter delay: TimeInterval = 0.25) {
        Task { [weak self, player] in
            await MediaPlayerBridge.shared.perform(player, command)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            self?.refreshForced()
        }
    }

    private func refreshForced() {
        holdUntil = .distantPast
        refresh()
    }
}
