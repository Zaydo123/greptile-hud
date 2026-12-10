import Foundation

// Small pure helpers used by Hatch's Dock widgets. Kept here so they're unit-tested.

// MARK: - Formatting

public enum WidgetFormat {
    /// "4:05", "25:00", "1:02:03". Negative values clamp to 0.
    public static func clock(_ seconds: TimeInterval, alwaysShowHours: Bool = false) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 || alwaysShowHours { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    /// Stopwatch style with hundredths: "0:04.27", "12:01.50", "1:02:03.4".
    public static func stopwatch(_ seconds: TimeInterval) -> String {
        let centis = Int(max(0, seconds) * 100 + 1e-6)
        let total = centis / 100
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        let hundredths = centis % 100
        if h > 0 { return String(format: "%d:%02d:%02d.%d", h, m, s, hundredths / 10) }
        return String(format: "%d:%02d.%02d", m, s, hundredths)
    }

    /// Compact human duration: "45s", "12m", "3h 20m", "4d 2h".
    public static func compactDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let d = total / 86_400, h = (total % 86_400) / 3600, m = (total % 3600) / 60
        if d > 0 { return h > 0 ? "\(d)d \(h)h" : "\(d)d" }
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        if m > 0 { return "\(m)m" }
        return "\(total)s"
    }

    /// Short byte count with one decimal under 10: "0 B", "512 B", "1.2 KB", "34 MB", "1.5 GB".
    public static func bytes(_ value: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var v = max(0, value)
        var i = 0
        while v >= 1000, i < units.count - 1 { v /= 1000; i += 1 }
        if i == 0 { return "\(Int(v)) B" }
        return v < 10 ? String(format: "%.1f %@", v, units[i]) : String(format: "%.0f %@", v, units[i])
    }

    /// Transfer rate: "0 KB/s", "12 KB/s", "1.4 MB/s".
    public static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1000 { return String(format: "%.0f KB/s", bytesPerSecond / 1000) }
        return bytes(bytesPerSecond) + "/s"
    }

    /// Temperature from Celsius in the requested unit, rounded: "21°".
    public static func temperature(_ celsius: Double, fahrenheit: Bool) -> String {
        let v = fahrenheit ? celsius * 9 / 5 + 32 : celsius
        let r = Int(v.rounded())
        return "\(r == 0 ? 0 : r)°"
    }
}

// MARK: - Day keys and streaks (habit tracker)

public enum WidgetDays {
    /// "2026-11-28" in `calendar`'s time zone.
    public static func key(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func date(fromKey key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Consecutive checked days ending today — or ending yesterday if today isn't checked yet
    /// (the streak is still alive until the day is over).
    public static func currentStreak(_ keys: Set<String>, today: Date, calendar: Calendar = .current) -> Int {
        var day = calendar.startOfDay(for: today)
        if !keys.contains(key(day, calendar: calendar)) {
            guard let y = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = y
        }
        var count = 0
        while keys.contains(key(day, calendar: calendar)) {
            count += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = prev
        }
        return count
    }

    /// Longest run of consecutive checked days.
    public static func bestStreak(_ keys: Set<String>, calendar: Calendar = .current) -> Int {
        let days = keys.compactMap { date(fromKey: $0, calendar: calendar) }.sorted()
        var best = 0, run = 0
        var last: Date?
        for d in days {
            if let last, let next = calendar.date(byAdding: .day, value: 1, to: last), calendar.isDate(next, inSameDayAs: d) {
                run += 1
            } else {
                run = 1
            }
            best = max(best, run)
            last = d
        }
        return best
    }
}

// MARK: - Video-call link detection (Next Meeting widget)

public enum WidgetMeetingLink {
    public enum Service: String, Sendable { case zoom = "Zoom", meet = "Google Meet", teams = "Microsoft Teams", webex = "Webex", facetime = "FaceTime" }

    private static let patterns: [(Service, String)] = [
        (.zoom, #"https://(?:[a-z0-9-]+\.)?zoom\.us/(?:j|my|w|s)/[A-Za-z0-9?=&._/-]+"#),
        (.zoom, #"zoommtg://[^\s"<>]+"#),
        (.meet, #"https://meet\.google\.com/[a-z]{3}-[a-z]{4}-[a-z]{3}(?:\?[^\s"<>]*)?"#),
        (.teams, #"https://teams\.(?:microsoft|live)\.com/(?:l/meetup-join|meet)/[^\s"<>]+"#),
        (.webex, #"https://[a-z0-9-]+\.webex\.com/[^\s"<>]+"#),
        (.facetime, #"https://facetime\.apple\.com/join[^\s"<>]+"#),
    ]

    /// First video-call link found in the given texts (event URL, location, notes), in order.
    public static func detect(in texts: [String?]) -> (service: Service, url: URL)? {
        for text in texts.compactMap({ $0 }) where !text.isEmpty {
            for (service, pattern) in patterns {
                guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
                let range = NSRange(text.startIndex..., in: text)
                if let m = re.firstMatch(in: text, range: range), let r = Range(m.range, in: text) {
                    var s = String(text[r])
                    while let last = s.last, ".,;)>]".contains(last) { s.removeLast() }
                    if let url = URL(string: s) { return (service, url) }
                }
            }
        }
        return nil
    }
}

// MARK: - WMO weather codes (Open-Meteo)

public enum WidgetWeatherCode {
    /// SF Symbol name and English description for a WMO weather interpretation code.
    public static func describe(_ code: Int, isDay: Bool = true) -> (symbol: String, text: String) {
        switch code {
        case 0: return (isDay ? "sun.max.fill" : "moon.stars.fill", "Clear")
        case 1: return (isDay ? "sun.max.fill" : "moon.fill", "Mostly clear")
        case 2: return (isDay ? "cloud.sun.fill" : "cloud.moon.fill", "Partly cloudy")
        case 3: return ("cloud.fill", "Cloudy")
        case 45, 48: return ("cloud.fog.fill", "Fog")
        case 51, 53, 55: return ("cloud.drizzle.fill", "Drizzle")
        case 56, 57: return ("cloud.sleet.fill", "Freezing drizzle")
        case 61, 63: return ("cloud.rain.fill", "Rain")
        case 65: return ("cloud.heavyrain.fill", "Heavy rain")
        case 66, 67: return ("cloud.sleet.fill", "Freezing rain")
        case 71, 73, 75, 77: return ("cloud.snow.fill", code == 75 ? "Heavy snow" : "Snow")
        case 80, 81: return (isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill", "Showers")
        case 82: return ("cloud.heavyrain.fill", "Heavy showers")
        case 85, 86: return ("cloud.snow.fill", "Snow showers")
        case 95: return ("cloud.bolt.rain.fill", "Thunderstorm")
        case 96, 99: return ("cloud.bolt.rain.fill", "Thunderstorm, hail")
        default: return ("cloud.fill", "—")
        }
    }
}

// MARK: - Noise generators (Ambient Sounds)

/// Realtime-safe noise generator (no allocation, no locks). Produces samples in roughly -1…1.
public struct WidgetNoise: Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
        case white, pink, brown, rain
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
        public var symbol: String {
            switch self {
            case .white: return "waveform"
            case .pink: return "wind"
            case .brown: return "water.waves"
            case .rain: return "cloud.rain.fill"
            }
        }
    }

    public let kind: Kind
    public let sampleRate: Double
    private var rng: UInt64
    // Pink (Paul Kellet's refined filter)
    private var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
    // Brown
    private var brown = 0.0
    // Rain: band-passed noise bed + random droplets + slow intensity swell
    private var lp1 = 0.0, lp2 = 0.0, hp = 0.0, hpIn = 0.0
    private var dropEnv = 0.0, dropLP = 0.0, dropDecay = 0.0, dropAmp = 0.0
    private var swell = 0.5, swellTarget = 0.5, swellCounter = 0

    public init(kind: Kind, sampleRate: Double = 48_000, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) {
        self.kind = kind
        self.sampleRate = max(8000, sampleRate)
        self.rng = seed == 0 ? 1 : seed
    }

    /// Uniform in -1…1.
    @inline(__always)
    private mutating func white() -> Double {
        rng ^= rng << 13
        rng ^= rng >> 7
        rng ^= rng << 17
        return Double(rng >> 11) / 9_007_199_254_740_992.0 * 2 - 1   // 53 random bits → [-1, 1)
    }

    @inline(__always)
    private mutating func pink() -> Double {
        let w = white()
        b0 = 0.99886 * b0 + w * 0.0555179
        b1 = 0.99332 * b1 + w * 0.0750759
        b2 = 0.96900 * b2 + w * 0.1538520
        b3 = 0.86650 * b3 + w * 0.3104856
        b4 = 0.55000 * b4 + w * 0.5329522
        b5 = -0.7616 * b5 - w * 0.0168980
        let out = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362
        b6 = w * 0.115926
        return out * 0.11
    }

    public mutating func next() -> Float {
        switch kind {
        case .white:
            return Float(white() * 0.5)
        case .pink:
            return Float(max(-1, min(1, pink())))
        case .brown:
            brown = (brown + 0.02 * white()) / 1.02
            return Float(max(-1, min(1, brown * 3.5)))
        case .rain:
            return Float(max(-1, min(1, rain())))
        }
    }

    private mutating func rain() -> Double {
        let sr = sampleRate
        // Bed: pink noise, high-passed (~400 Hz) and gently low-passed (~6 kHz) → hiss of falling rain.
        let p = pink()
        let hpCoeff = exp(-2 * Double.pi * 400 / sr)
        hp = hpCoeff * (hp + p - hpIn)
        hpIn = p
        let lpCoeff = 1 - exp(-2 * Double.pi * 6000 / sr)
        lp1 += lpCoeff * (hp - lp1)
        lp2 += lpCoeff * (lp1 - lp2)

        // Slow swell of intensity every ~1.5 s.
        swellCounter -= 1
        if swellCounter <= 0 {
            swellCounter = Int(sr * 1.5)
            swellTarget = 0.55 + 0.35 * (white() + 1) / 2
        }
        swell += (swellTarget - swell) * (1 / (sr * 0.8))

        // Droplets: sparse short ticks of low-passed noise.
        if dropEnv < 0.001, white() > 1 - 2 * (55 / sr) {      // ~55 drops per second
            dropEnv = 1
            dropAmp = 0.25 + 0.6 * (white() + 1) / 2
            dropDecay = exp(-1 / (sr * (0.004 + 0.012 * (white() + 1) / 2)))
        }
        let dropNoise = white()
        dropLP += 0.35 * (dropNoise - dropLP)
        let drop = dropLP * dropEnv * dropAmp
        dropEnv *= dropDecay

        return (lp2 * 1.6 * swell + drop * 0.5) * 0.9
    }
}
