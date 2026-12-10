import AppKit
import SwiftUI

/// Now Playing for Apple Music and Spotify via AppleScript (run on a private serial queue).
/// Only talks to players that are already running — it never launches them.
@MainActor
final class WNowPlaying: WPollingSampler {
    override var touchesPrivateData: Bool { true }
    static let shared = WNowPlaying()

    enum Player: String { case music = "Music", spotify = "Spotify"
        var bundleID: String { self == .music ? "com.apple.Music" : "com.spotify.client" }
    }

    struct Track: Equatable {
        var player: Player
        var playing: Bool
        var title: String
        var artist: String
        var album: String
        var duration: Double
        var position: Double
        var trackID: String
        var sampledAt: Date

        func position(at now: Date) -> Double {
            guard playing else { return position }
            return min(duration > 0 ? duration : .infinity, position + now.timeIntervalSince(sampledAt))
        }
    }

    @Published private(set) var track: Track?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var automationDenied = false
    private var artworkID: String?
    private var observers: [NSObjectProtocol] = []

    override var interval: TimeInterval { track?.playing == true ? 3 : 5 }

    override func begin() {
        let dnc = DistributedNotificationCenter.default()
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            observers.append(dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            })
        }
        super.begin()
    }

    override func end() {
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers = []
        super.end()
    }

    private static func running(_ p: Player) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: p.bundleID).isEmpty
    }

    override func poll() {
        let players = [Player.music, .spotify].filter(Self.running)
        guard !players.isEmpty else {
            track = nil
            artwork = nil
            artworkID = nil
            return
        }
        let needArtworkFor = artworkID
        Task.detached(priority: .utility) {
            var results: [Track] = []
            var denied = false
            for p in players {
                switch WAppleScript.run(Self.statusScript(p)) {
                case .success(let s): if let t = Self.parse(s, player: p) { results.append(t) }
                case .failure(let code): if code == -1743 { denied = true }
                }
            }
            let best = results.first(where: \.playing) ?? results.first
            var art: NSImage?? = .none
            if let best, best.trackID != needArtworkFor {
                art = .some(best.player == .music ? WAppleScript.musicArtwork() : nil)
            }
            let finalArt = art
            let wasDenied = denied
            await MainActor.run {
                let me = WNowPlaying.shared
                me.automationDenied = wasDenied
                me.track = best
                if case .some(let image) = finalArt {
                    me.artwork = image
                    me.artworkID = best?.trackID
                }
                if best == nil { me.artwork = nil; me.artworkID = nil }
                me.restartTimer()
            }
        }
    }

    nonisolated private static func statusScript(_ p: Player) -> String {
        let sep = "(character id 30)"
        switch p {
        case .music:
            return """
            tell application "Music"
              if player state is stopped then return "stopped"
              set t to current track
              return (player state as text) & \(sep) & (name of t) & \(sep) & (artist of t) & \(sep) & (album of t) & \(sep) & ((duration of t) as text) & \(sep) & (player position as text) & \(sep) & ((persistent ID of t) as text)
            end tell
            """
        case .spotify:
            return """
            tell application "Spotify"
              if player state is stopped then return "stopped"
              set t to current track
              return (player state as text) & \(sep) & (name of t) & \(sep) & (artist of t) & \(sep) & (album of t) & \(sep) & (((duration of t) / 1000) as text) & \(sep) & (player position as text) & \(sep) & (id of t)
            end tell
            """
        }
    }

    nonisolated private static func parse(_ s: String, player: Player) -> Track? {
        let parts = s.components(separatedBy: "\u{1E}")
        guard parts.count >= 7 else { return nil }
        func num(_ x: String) -> Double { Double(x.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        return Track(player: player, playing: parts[0] == "playing", title: parts[1], artist: parts[2], album: parts[3],
                     duration: num(parts[4]), position: num(parts[5]), trackID: parts[6], sampledAt: Date())
    }

    // MARK: Controls

    func command(_ cmd: String) {
        guard let p = track?.player ?? ([Player.music, .spotify].first(where: Self.running)) else { return }
        let script = "tell application \"\(p.rawValue)\" to \(cmd)"
        Task.detached(priority: .userInitiated) {
            _ = WAppleScript.run(script)
            try? await Task.sleep(nanoseconds: 250_000_000)
            await MainActor.run { WNowPlaying.shared.poll() }
        }
        if cmd == "playpause", var t = track {
            t.position = t.position(at: Date())
            t.sampledAt = Date()
            t.playing.toggle()
            track = t
        }
    }

    func playPause() { command("playpause") }
    func next() { command("next track") }
    func previous() { command("previous track") }

    func openPlayer() {
        guard let p = track?.player,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: p.bundleID).first else { return }
        app.activate()
    }

    var playerIcon: NSImage? {
        guard let p = track?.player,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: p.bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// Serialised NSAppleScript execution off the main thread (NSAppleScript isn't thread-safe).
enum WAppleScript {
    enum Outcome { case success(String), failure(Int) }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var compiled: [String: NSAppleScript] = [:]

    static func run(_ source: String) -> Outcome {
        lock.lock(); defer { lock.unlock() }
        let script: NSAppleScript
        if let s = compiled[source] { script = s } else {
            guard let s = NSAppleScript(source: source) else { return .failure(-1) }
            compiled[source] = s
            script = s
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error { return .failure((error[NSAppleScript.errorNumber] as? Int) ?? -1) }
        return .success(result.stringValue ?? "")
    }

    static func musicArtwork() -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        let source = "tell application \"Music\" to get raw data of artwork 1 of current track"
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        guard error == nil else { return nil }
        let data = result.data
        return data.isEmpty ? nil : NSImage(data: data)
    }
}

// MARK: - Views

struct WArtwork: View {
    let image: NSImage?
    let fallback: NSImage?
    var radius: CGFloat

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [.pink.opacity(0.85), .purple.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let fallback {
                    Image(nsImage: fallback).resizable().interpolation(.high).aspectRatio(contentMode: .fit).padding(radius * 0.6)
                } else {
                    Image(systemName: "music.note").resizable().aspectRatio(contentMode: .fit).foregroundStyle(.white.opacity(0.9))
                        .padding(radius * 1.1)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
    }
}

private struct WVolumeFlash: View {
    let level: Float
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "speaker.wave.2.fill").font(.system(size: 9, weight: .bold))
            Capsule().fill(Color.white.opacity(0.3)).frame(width: 34, height: 4)
                .overlay(alignment: .leading) { Capsule().fill(Color.white).frame(width: 34 * CGFloat(level), height: 4) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(Capsule().fill(.black.opacity(0.55)))
    }
}

struct WNowPlayingTile: View {
    let ctx: WidgetContext
    @ObservedObject private var np = WNowPlaying.shared
    @ObservedObject private var out = WAudioDevice.output
    @Environment(\.wPreview) private var preview
    @State private var flashUntil = Date.distantPast

    private var track: WNowPlaying.Track? {
        if let t = np.track { return t }
        return preview ? WNowPlaying.Track(player: .music, playing: true, title: "Midnight City", artist: "M83", album: "Hurry Up",
                                           duration: 244, position: 92, trackID: "x", sampledAt: Date()) : nil
    }

    var body: some View {
        let m = WM(ctx)
        WTile(ctx, padding: m.short * 0.09) {
            if let t = track {
                if m.isSmall {
                    WArtwork(image: np.artwork, fallback: np.playerIcon, radius: m.short * 0.16)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: t.playing ? "waveform" : "pause.fill")
                                .font(.system(size: m.short * 0.13, weight: .bold)).foregroundStyle(.white)
                                .padding(m.short * 0.05)
                                .background(Circle().fill(.black.opacity(0.45)))
                                .padding(m.short * 0.04)
                        }
                } else {
                    m.axis(spacing: m.pad) {
                        WArtwork(image: np.artwork, fallback: np.playerIcon, radius: m.short * 0.14)
                            .frame(width: m.short * (m.isWide && m.horizontal ? 0.7 : 0.82),
                                   height: m.short * (m.isWide && m.horizontal ? 0.7 : 0.82))
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                            Text(t.title).font(m.font(0.17, .semibold)).lineLimit(1)
                            Text(t.artist).font(m.font(0.14, .medium)).foregroundStyle(.secondary).lineLimit(1)
                            if m.isLarge && m.horizontal {
                                TimelineView(.periodic(from: .now, by: 1)) { tl in
                                    WMeter(value: t.duration > 0 ? t.position(at: tl.date) / t.duration : 0, color: .primary.opacity(0.6))
                                        .frame(height: max(2, m.short * 0.05)).padding(.top, m.short * 0.05)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                        controls(t, m: m)
                    }
                }
            } else {
                WTileMessage(m: m, symbol: np.automationDenied ? "exclamationmark.lock" : "music.note",
                             text: np.automationDenied ? "Allow Automation" : "Not playing", color: .pink)
            }
        }
        .overlay(alignment: .top) {
            TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                if tl.date < flashUntil { WVolumeFlash(level: out.volume).padding(.top, 3).transition(.opacity) }
            }
        }
        .wOnScroll { dy in
            out.nudge(Float(dy) * 0.004)
            flashUntil = Date().addingTimeInterval(1.2)
        }
        .wSubscribe(np, out)
    }

    @ViewBuilder
    private func controls(_ t: WNowPlaying.Track, m: WM) -> some View {
        let size = m.short * (m.horizontal ? 0.38 : 0.3)
        let layout = m.horizontal ? AnyLayout(HStackLayout(spacing: m.short * 0.04)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            if m.isLarge || !m.horizontal { button("backward.fill", size: size) { np.previous() } }
            button(t.playing ? "pause.fill" : "play.fill", size: size * 1.15) { np.playPause() }
            if m.isLarge || !m.horizontal { button("forward.fill", size: size) { np.next() } }
        }
    }

    private func button(_ symbol: String, size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.5, weight: .bold)).frame(width: size, height: size).contentShape(Rectangle())
        }
        .buttonStyle(WPressStyle())
    }
}

struct WNowPlayingExpanded: View {
    @ObservedObject private var np = WNowPlaying.shared
    @ObservedObject private var out = WAudioDevice.output

    var body: some View {
        WPopover("Now Playing", symbol: "music.note", color: .pink, subtitle: np.track?.player.rawValue, accessory: {
            if np.track != nil { WCircleButton(symbol: "arrow.up.forward.app", size: 26, help: "Show player") { np.openPlayer() } }
        }) {
            if let t = np.track {
                VStack(spacing: 10) {
                    WArtwork(image: np.artwork, fallback: np.playerIcon, radius: 12).frame(width: 140, height: 140)
                    VStack(spacing: 2) {
                        Text(t.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Text([t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " — "))
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { tl in
                        let pos = t.position(at: tl.date)
                        VStack(spacing: 2) {
                            WMeter(value: t.duration > 0 ? pos / t.duration : 0, color: .pink).frame(height: 4)
                            HStack {
                                Text(timeString(pos)); Spacer(); Text("-" + timeString(max(0, t.duration - pos)))
                            }
                            .font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 28) {
                        WCircleButton(symbol: "backward.fill", size: 36) { np.previous() }
                        WCircleButton(symbol: t.playing ? "pause.fill" : "play.fill", size: 46, tint: .pink, filled: true) { np.playPause() }
                        WCircleButton(symbol: "forward.fill", size: 36) { np.next() }
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                        WSlider(value: Double(out.volume), tint: .primary.opacity(0.55), thickness: 5) { out.setVolume(Float($0)) }
                            .frame(height: 14)
                        Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            } else {
                WPopoverMessage(symbol: np.automationDenied ? "exclamationmark.lock" : "music.note",
                                title: np.automationDenied ? "Automation permission needed" : "Nothing playing",
                                message: np.automationDenied
                                    ? "Allow Hatch to control Music and Spotify in System Settings › Privacy & Security › Automation."
                                    : "Play something in Music or Spotify. Scroll over the widget to change the volume.",
                                buttonTitle: np.automationDenied ? "Open Settings" : nil) {
                    WSystem.openPrivacyPane("Privacy_Automation")
                }
            }
        }
        .wSubscribe(np, out)
    }

    private func timeString(_ s: Double) -> String {
        let t = Int(s)
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
