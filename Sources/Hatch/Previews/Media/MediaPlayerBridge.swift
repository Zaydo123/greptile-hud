import AppKit
import Foundation

/// Players with Now Playing controls.
enum MediaPlayerKind: String, CaseIterable, Sendable {
    case music = "com.apple.Music"
    case spotify = "com.spotify.client"

    var displayName: String { self == .music ? "Music" : "Spotify" }
    var bundleID: String { rawValue }
}

struct MediaNowPlaying: Equatable, Sendable {
    var isPlaying: Bool
    var title: String
    var artist: String
    var album: String
    /// Seconds; 0 for streams without a duration.
    var duration: Double
    /// Seconds, as of `fetchedAt`.
    var position: Double
    /// 0…100
    var volume: Double
    var trackID: String
    var artworkURL: String?
    var fetchedAt: Date

    var trackKey: String { "\(trackID)|\(title)|\(artist)" }
}

enum MediaFetchResult: Sendable {
    case playing(MediaNowPlaying)
    case idle
    case notRunning
    case denied
    case failed
}

enum MediaCommand: Sendable {
    case playPause, next, previous
    case seek(Double)
    case volume(Int)
}

/// Talks to Music and Spotify over AppleScript. Every script runs on one serial background
/// queue (NSAppleScript is not thread-safe) and never launches a player that isn't running.
final class MediaPlayerBridge: @unchecked Sendable {
    static let shared = MediaPlayerBridge()

    private let queue = DispatchQueue(label: "hatch.media.applescript", qos: .userInitiated)
    /// Compiled scripts by source; only touched on `queue`.
    private var compiled: [String: NSAppleScript] = [:]

    private init() {}

    func fetch(_ player: MediaPlayerKind) async -> MediaFetchResult {
        let source = Self.statusScript(player)
        return await withCheckedContinuation { cont in
            queue.async {
                let (desc, error) = self.run(source, cache: true)
                cont.resume(returning: Self.parse(desc, error: error, player: player))
            }
        }
    }

    func perform(_ player: MediaPlayerKind, _ command: MediaCommand) async {
        let body: String
        switch command {
        case .playPause: body = "playpause"
        case .next: body = "next track"
        case .previous: body = "previous track"
        case .seek(let s): body = "set player position to \(String(format: "%.2f", max(0, s)))"
        case .volume(let v): body = "set sound volume to \(min(100, max(0, v)))"
        }
        let source = """
        if application id "\(player.bundleID)" is running then
            tell application id "\(player.bundleID)" to \(body)
        end if
        """
        // Seek/volume values vary, so don't fill the cache with one-off scripts.
        let cacheable: Bool
        switch command {
        case .seek, .volume: cacheable = false
        default: cacheable = true
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                _ = self.run(source, cache: cacheable)
                cont.resume()
            }
        }
    }

    /// Raw artwork bytes of the current Music track (JPEG/PNG), if any.
    func musicArtwork() async -> Data? {
        let source = """
        if application id "com.apple.Music" is running then
            tell application id "com.apple.Music"
                try
                    if (count of artworks of current track) > 0 then return raw data of artwork 1 of current track
                end try
            end tell
        end if
        return ""
        """
        return await withCheckedContinuation { cont in
            queue.async {
                let (desc, _) = self.run(source, cache: true)
                guard let desc, desc.descriptorType != typeUnicodeText, desc.descriptorType != typeNull else {
                    cont.resume(returning: nil)
                    return
                }
                let data = desc.data
                cont.resume(returning: data.isEmpty ? nil : data)
            }
        }
    }

    // MARK: - Scripts

    private static func statusScript(_ player: MediaPlayerKind) -> String {
        let id = player.bundleID
        let fields: String
        switch player {
        case .music:
            fields = "{st, (name of t as text), (artist of t as text), (album of t as text), (duration of t), (player position), (sound volume), (persistent ID of t as text), \"\"}"
        case .spotify:
            fields = "{st, (name of t as text), (artist of t as text), (album of t as text), ((duration of t) / 1000), (player position), (sound volume), (id of t as text), (artwork url of t as text)}"
        }
        return """
        if application id "\(id)" is running then
            tell application id "\(id)"
                try
                    set st to (player state as text)
                    if st is "stopped" then return {"stopped"}
                    set t to current track
                    return \(fields)
                on error errMsg number errNum
                    if errNum is -1743 then return {"denied"}
                    return {"error"}
                end try
            end tell
        end if
        return {"notrunning"}
        """
    }

    // MARK: - Execution (on `queue`)

    private func run(_ source: String, cache: Bool) -> (NSAppleEventDescriptor?, Int?) {
        let script: NSAppleScript
        if let s = compiled[source] {
            script = s
        } else {
            guard let s = NSAppleScript(source: source) else { return (nil, nil) }
            var compileError: NSDictionary?
            guard s.compileAndReturnError(&compileError) else {
                return (nil, (compileError?[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? -1)
            }
            script = s
            if cache { compiled[source] = s }
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            return (nil, (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? -1)
        }
        return (result, nil)
    }

    private static func parse(_ desc: NSAppleEventDescriptor?, error: Int?, player: MediaPlayerKind) -> MediaFetchResult {
        if error == -1743 || error == -1744 { return .denied }
        guard let desc, desc.numberOfItems >= 1, let status = desc.atIndex(1)?.stringValue else { return .failed }
        switch status {
        case "notrunning": return .notRunning
        case "stopped": return .idle
        case "denied": return .denied
        case "error": return .idle
        default: break
        }
        guard desc.numberOfItems >= 8 else { return .failed }
        func string(_ i: Int) -> String { desc.atIndex(i)?.stringValue ?? "" }
        func double(_ i: Int) -> Double {
            guard let d = desc.atIndex(i), d.descriptorType != typeNull else { return 0 }
            let v = d.doubleValue
            return v.isFinite ? v : 0
        }
        let title = string(2)
        guard !title.isEmpty else { return .idle }
        let artwork = desc.numberOfItems >= 9 ? string(9) : ""
        let np = MediaNowPlaying(isPlaying: status == "playing", title: title, artist: string(3), album: string(4),
                                 duration: max(0, double(5)), position: max(0, double(6)), volume: double(7),
                                 trackID: string(8), artworkURL: artwork.isEmpty ? nil : artwork, fetchedAt: Date())
        return .playing(np)
    }
}
