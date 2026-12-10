import Foundation

/// Global widget settings shown in Settings › Widgets. Per-instance options use `WidgetStorage`.
struct WidgetPreferences: Codable, Equatable {
    enum TemperatureUnit: String, Codable, CaseIterable, Identifiable {
        case celsius, fahrenheit
        var id: String { rawValue }
        var title: String { self == .celsius ? "°C" : "°F" }
    }

    struct Location: Codable, Equatable {
        var name: String
        var latitude: Double
        var longitude: Double
        var timeZoneID: String? = nil
        var timeZone: TimeZone { timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current }
    }

    // Clocks
    var use24Hour: Bool = WidgetPreferences.localeUses24Hour
    var showSeconds = false

    // Weather & sun
    var temperatureUnit: TemperatureUnit = Locale.current.measurementSystem == .us ? .fahrenheit : .celsius
    /// Master switch for every network request made by widgets (weather + city search).
    var weatherOnline = false
    var location: Location? = nil

    // Clipboard
    var clipboardEnabled = false
    var clipboardMaxItems = 25
    var clipboardImages = true

    // Pomodoro (minutes)
    var pomodoroWork: Double = 25
    var pomodoroShortBreak: Double = 5
    var pomodoroLongBreak: Double = 15
    var pomodoroCycles = 4
    var pomodoroAutoStart = true
    var pomodoroSound = true

    // Timer presets (minutes)
    var timerPresets: [Int] = [1, 3, 5, 10, 15, 25, 45, 60]

    // Ambient sounds
    var ambientKind: WidgetNoise.Kind = .rain
    var ambientVolume: Double = 0.5
    /// Stop playing after this many minutes; 0 = never.
    var ambientSleepMinutes: Double = 0

    // System monitors
    var systemInterval: Double = 2

    // Recent files
    var recentFilesDays = 3

    static var localeUses24Hour: Bool {
        let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? ""
        return !format.contains("a")
    }

    var pomodoroConfig: WidgetPomodoro.Config {
        WidgetPomodoro.Config(work: pomodoroWork * 60, shortBreak: pomodoroShortBreak * 60, longBreak: pomodoroLongBreak * 60,
                              cyclesBeforeLongBreak: pomodoroCycles, autoStart: pomodoroAutoStart)
    }

    var fahrenheit: Bool { temperatureUnit == .fahrenheit }
}

@MainActor
enum WidgetPrefs {
    static let store = PersistedStore(name: "widgets-settings", default: WidgetPreferences())
    static var current: WidgetPreferences { store.value }
}

/// Time formatting that honours the 24-hour / seconds preferences.
enum WTime {
    private static var cache: [String: DateFormatter] = [:]
    private static let lock = NSLock()

    static func formatter(_ format: String, timeZone: TimeZone? = nil) -> DateFormatter {
        let key = format + "|" + (timeZone?.identifier ?? "")
        lock.lock(); defer { lock.unlock() }
        if let f = cache[key] { return f }
        let f = DateFormatter()
        f.locale = .current
        f.dateFormat = format
        if let timeZone { f.timeZone = timeZone }
        cache[key] = f
        return f
    }

    static func template(_ template: String, timeZone: TimeZone? = nil) -> DateFormatter {
        let format = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: .current) ?? template
        return formatter(format, timeZone: timeZone)
    }

    /// ("10:42", "PM") or ("22:42", nil).
    static func parts(_ date: Date, use24: Bool, seconds: Bool, timeZone: TimeZone? = nil) -> (time: String, suffix: String?) {
        let base = use24 ? (seconds ? "HH:mm:ss" : "HH:mm") : (seconds ? "h:mm:ss" : "h:mm")
        let t = formatter(base, timeZone: timeZone).string(from: date)
        guard !use24 else { return (t, nil) }
        let f = formatter("a", timeZone: timeZone)
        return (t, f.string(from: date))
    }

    static func short(_ date: Date, use24: Bool, timeZone: TimeZone? = nil) -> String {
        let p = parts(date, use24: use24, seconds: false, timeZone: timeZone)
        return p.suffix.map { "\(p.time) \($0)" } ?? p.time
    }

    /// Calendar-aware components (hour 0–23, minute, second, fractional second) in a time zone.
    static func components(_ date: Date, timeZone: TimeZone = .current) -> (h: Int, m: Int, s: Int, frac: Double) {
        var cal = Calendar.current
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        return (c.hour ?? 0, c.minute ?? 0, c.second ?? 0, Double(c.nanosecond ?? 0) / 1e9)
    }
}
