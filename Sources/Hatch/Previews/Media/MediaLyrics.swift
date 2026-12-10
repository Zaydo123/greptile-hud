import Foundation

struct MediaLyricLine: Equatable, Sendable {
    let time: Double
    let text: String
}

enum MediaLyricsState: Equatable {
    case off
    case loading
    case unavailable
    case lines([MediaLyricLine])
}

/// Synced lyrics from lrclib.net. Only used when the user turns on the "(online)" lyrics option.
enum MediaLyricsService {
    private struct Record: Decodable {
        let syncedLyrics: String?
        let duration: Double?
        let instrumental: Bool?
    }

    @MainActor private static var cache: [String: [MediaLyricLine]] = [:]
    @MainActor private static var misses: Set<String> = []

    /// Returns synced lines for the track, or nil when lrclib has none.
    @MainActor
    static func lyrics(for track: MediaNowPlaying) async -> [MediaLyricLine]? {
        let key = track.trackKey
        if let hit = cache[key] { return hit }
        if misses.contains(key) { return nil }
        let result = await fetch(title: track.title, artist: track.artist, album: track.album, duration: track.duration)
        if Task.isCancelled { return nil }  // stopped mid-lookup: don't cache, don't record a miss
        if let result {
            if cache.count > 50 { cache.removeAll() }
            cache[key] = result
        } else {
            misses.insert(key)
        }
        return result
    }

    private static func request(_ path: String, _ items: [URLQueryItem]) -> URLRequest? {
        var comps = URLComponents(string: "https://lrclib.net\(path)")
        comps?.queryItems = items
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 8)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        req.setValue("Hatch/\(version) (open-source macOS app)", forHTTPHeaderField: "User-Agent")
        return req
    }

    private static func fetch(title: String, artist: String, album: String, duration: Double) async -> [MediaLyricLine]? {
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        // Exact match first…
        var items = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        if !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        if duration > 0 { items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        if let req = request("/api/get", items),
           let (data, response) = try? await URLSession.shared.data(for: req),
           (response as? HTTPURLResponse)?.statusCode == 200,
           let record = try? JSONDecoder().decode(Record.self, from: data),
           let synced = record.syncedLyrics, !synced.isEmpty {
            let lines = parseLRC(synced)
            if !lines.isEmpty { return lines }
        }
        // …then a search, picking the closest duration with synced lyrics — unless the
        // session stopped meanwhile (Hatch switched off): no second request.
        if Task.isCancelled { return nil }
        let search = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        guard let req = request("/api/search", search),
              let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let records = try? JSONDecoder().decode([Record].self, from: data) else { return nil }
        let candidates = records.filter { ($0.syncedLyrics?.isEmpty == false) }
        let best = candidates.min { a, b in
            abs((a.duration ?? 0) - duration) < abs((b.duration ?? 0) - duration)
        }
        guard let best, let synced = best.syncedLyrics,
              duration <= 0 || abs((best.duration ?? duration) - duration) < 8 else { return nil }
        let lines = parseLRC(synced)
        return lines.isEmpty ? nil : lines
    }

    /// Parses LRC text ("[mm:ss.xx] line", several timestamps per line allowed; metadata tags skipped).
    static func parseLRC(_ text: String) -> [MediaLyricLine] {
        var out: [MediaLyricLine] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw)
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                guard let t = timestamp(tag) else { break }
                times.append(t)
                rest = rest[rest.index(after: close)...]
            }
            guard !times.isEmpty else { continue }
            let line = rest.trimmingCharacters(in: .whitespaces)
            for t in times { out.append(MediaLyricLine(time: t, text: line)) }
        }
        return out.sorted { $0.time < $1.time }
    }

    private static func timestamp(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let nums = parts.map { Double($0.replacingOccurrences(of: ",", with: ".")) }
        guard nums.allSatisfy({ $0 != nil }) else { return nil }
        let v = nums.map { $0! }
        return parts.count == 2 ? v[0] * 60 + v[1] : v[0] * 3600 + v[1] * 60 + v[2]
    }

    /// Index of the line being sung at `position` (seconds), or nil before the first line.
    static func currentIndex(in lines: [MediaLyricLine], at position: Double) -> Int? {
        var lo = 0, hi = lines.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= position + 0.15 { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return found
    }
}
