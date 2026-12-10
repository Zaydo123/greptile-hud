import Combine
import Foundation
import SwiftUI

/// Cached forecast (so the widgets work offline with the last data).
struct WWeatherData: Codable, Equatable {
    struct Current: Codable, Equatable {
        var temp: Double
        var apparent: Double
        var code: Int
        var isDay: Bool
        var wind: Double
        var humidity: Double
    }

    struct Day: Codable, Equatable {
        var date: Date
        var code: Int
        var max: Double
        var min: Double
        var precip: Int?
    }

    struct Hour: Codable, Equatable {
        var time: Date
        var temp: Double
        var code: Int
        var isDay: Bool
    }

    var fetched: Date
    var latitude: Double
    var longitude: Double
    var timeZoneID: String
    var current: Current
    var daily: [Day]
    var hourly: [Hour]

    var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }

    func upcomingHours(from now: Date, count: Int) -> [Hour] {
        Array(hourly.filter { $0.time > now.addingTimeInterval(-3600) }.prefix(count))
    }

    static let sample: WWeatherData = {
        let now = Date()
        let start = Calendar.current.startOfDay(for: now)
        let codes = [1, 2, 3, 61, 80, 0, 2]
        return WWeatherData(
            fetched: now, latitude: 38.72, longitude: -9.14, timeZoneID: TimeZone.current.identifier,
            current: Current(temp: 18.4, apparent: 17.6, code: 2, isDay: true, wind: 12, humidity: 64),
            daily: (0..<7).map { i in
                Day(date: start.addingTimeInterval(Double(i) * 86_400), code: codes[i], max: 19 + Double(i % 3), min: 11 + Double(i % 2),
                    precip: [10, 20, 40, 80, 60, 0, 10][i])
            },
            hourly: (0..<24).map { i in
                let t = now.addingTimeInterval(Double(i) * 3600)
                return Hour(time: t, temp: 18 - Double(i) * 0.3, code: i < 4 ? 2 : 3, isDay: i < 6)
            })
    }()
}

private struct WWeatherCache: Codable, Equatable {
    var data: WWeatherData? = nil
}

/// Open-Meteo client. Does nothing unless the user turned on "Allow online weather" and set a
/// location. No API key, no account, no location services: coordinates come from Settings.
@MainActor
final class WWeather: WSampler {
    override var touchesPrivateData: Bool { true }
    static let shared = WWeather()

    private let cache = PersistedStore(name: "widgets-weather-cache", default: WWeatherCache())
    @Published private(set) var loading = false
    @Published private(set) var lastError: String?
    private var timer: Timer?
    private var forward: AnyCancellable?
    /// The forecast request in flight; cancelled when the last weather widget goes away.
    private var fetchTask: Task<Void, Never>?

    override init() {
        super.init()
        forward = cache.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var data: WWeatherData? { cache.value.data }

    override func begin() {
        refreshIfNeeded()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { WWeather.shared.refreshIfNeeded() }
        }
    }

    override func end() {
        fetchTask?.cancel()
        fetchTask = nil
        loading = false
        timer?.invalidate()
        timer = nil
    }

    /// Fetches when online weather is allowed, a location is set and the cache is stale/mismatched.
    func refreshIfNeeded(force: Bool = false) {
        let p = WidgetPrefs.current
        guard p.weatherOnline, let loc = p.location, !loading else { return }
        if !force, let d = data, abs(d.latitude - loc.latitude) < 0.01, abs(d.longitude - loc.longitude) < 0.01,
           Date().timeIntervalSince(d.fetched) < 30 * 60 { return }
        fetch(loc)
    }

    private func fetch(_ loc: WidgetPreferences.Location) {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", loc.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", loc.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day,wind_speed_10m,relative_humidity_2m"),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "forecast_days", value: "7"),
        ]
        guard let url = c.url else { return }
        loading = true
        fetchTask = Task {
            do {
                let (body, response) = try await WWeather.session.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let r = try JSONDecoder().decode(ForecastResponse.self, from: body)
                try Task.checkCancellation()  // stopped meanwhile: don't persist anything
                cache.value.data = r.toData(latitude: loc.latitude, longitude: loc.longitude)
                lastError = nil
            } catch {
                if Task.isCancelled { return }  // end() already reset state
                lastError = "Couldn't update weather (\(error.localizedDescription))"
            }
            loading = false
            fetchTask = nil
        }
    }

    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }()

    // MARK: Geocoding

    struct Place: Identifiable, Equatable {
        let id: Int
        let name: String
        let detail: String
        let latitude: Double
        let longitude: Double
        let timeZoneID: String?
    }

    /// City search via Open-Meteo's geocoding API (only call when online weather is allowed).
    static func search(_ query: String) async throws -> [Place] {
        var c = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        c.queryItems = [URLQueryItem(name: "name", value: query), URLQueryItem(name: "count", value: "8"),
                        URLQueryItem(name: "language", value: Locale.current.language.languageCode?.identifier ?? "en"),
                        URLQueryItem(name: "format", value: "json")]
        guard let url = c.url else { return [] }
        let (body, _) = try await session.data(from: url)
        let r = try JSONDecoder().decode(GeoResponse.self, from: body)
        return (r.results ?? []).map {
            Place(id: $0.id, name: $0.name, detail: [$0.admin1, $0.country].compactMap { $0 }.joined(separator: ", "),
                  latitude: $0.latitude, longitude: $0.longitude, timeZoneID: $0.timezone)
        }
    }

    // MARK: Response types

    private struct ForecastResponse: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let apparent_temperature: Double?
            let weather_code: Int
            let is_day: Int?
            let wind_speed_10m: Double?
            let relative_humidity_2m: Double?
        }
        struct Hourly: Decodable {
            let time: [Double]
            let temperature_2m: [Double?]
            let weather_code: [Int?]
            let is_day: [Int?]?
        }
        struct Daily: Decodable {
            let time: [Double]
            let weather_code: [Int?]
            let temperature_2m_max: [Double?]
            let temperature_2m_min: [Double?]
            let precipitation_probability_max: [Int?]?
        }
        let timezone: String?
        let current: Current
        let hourly: Hourly?
        let daily: Daily?

        func toData(latitude: Double, longitude: Double) -> WWeatherData {
            var days: [WWeatherData.Day] = []
            if let d = daily {
                for i in d.time.indices {
                    days.append(WWeatherData.Day(date: Date(timeIntervalSince1970: d.time[i]),
                                                 code: d.weather_code[safe: i].flatMap { $0 } ?? 0,
                                                 max: d.temperature_2m_max[safe: i].flatMap { $0 } ?? 0,
                                                 min: d.temperature_2m_min[safe: i].flatMap { $0 } ?? 0,
                                                 precip: d.precipitation_probability_max?[safe: i].flatMap { $0 }))
                }
            }
            var hours: [WWeatherData.Hour] = []
            if let h = hourly {
                for i in h.time.indices {
                    guard let t = h.temperature_2m[safe: i].flatMap({ $0 }) else { continue }
                    hours.append(WWeatherData.Hour(time: Date(timeIntervalSince1970: h.time[i]), temp: t,
                                                   code: h.weather_code[safe: i].flatMap { $0 } ?? 0,
                                                   isDay: (h.is_day?[safe: i].flatMap { $0 } ?? 1) == 1))
                }
            }
            return WWeatherData(fetched: Date(), latitude: latitude, longitude: longitude,
                                timeZoneID: timezone ?? TimeZone.current.identifier,
                                current: .init(temp: current.temperature_2m, apparent: current.apparent_temperature ?? current.temperature_2m,
                                               code: current.weather_code, isDay: (current.is_day ?? 1) == 1,
                                               wind: current.wind_speed_10m ?? 0, humidity: current.relative_humidity_2m ?? 0),
                                daily: days, hourly: hours)
        }
    }

    private struct GeoResponse: Decodable {
        struct Result: Decodable {
            let id: Int
            let name: String
            let latitude: Double
            let longitude: Double
            let country: String?
            let admin1: String?
            let timezone: String?
        }
        let results: [Result]?
    }
}

fileprivate extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Location picker (Settings pane and weather popovers)

struct WLocationPicker: View {
    @ObservedObject private var prefs = WidgetPrefs.store
    var compact = false
    @State private var query = ""
    @State private var results: [WWeather.Place] = []
    @State private var searching = false
    @State private var message: String?
    @State private var lat = ""
    @State private var lon = ""
    @State private var manualName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let loc = prefs.value.location {
                HStack(spacing: 6) {
                    Image(systemName: "mappin.circle.fill").foregroundStyle(.red)
                    Text(loc.name).font(.system(size: 12.5, weight: .semibold))
                    Text(String(format: "%.3f, %.3f", loc.latitude, loc.longitude)).font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove") { prefs.value.location = nil }.controlSize(.small)
                }
            }
            HStack(spacing: 6) {
                TextField(prefs.value.weatherOnline ? "Search for a city (online)" : "City search needs online weather",
                          text: $query)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!prefs.value.weatherOnline)
                    .onSubmit(search)
                Button(searching ? "Searching…" : "Search", action: search)
                    .disabled(!prefs.value.weatherOnline || query.trimmingCharacters(in: .whitespaces).isEmpty || searching)
            }
            if let message { Text(message).font(.system(size: 11)).foregroundStyle(.secondary) }
            ForEach(results) { place in
                Button {
                    prefs.value.location = .init(name: place.name, latitude: place.latitude, longitude: place.longitude,
                                                 timeZoneID: place.timeZoneID)
                    results = []
                    query = ""
                    WWeather.shared.refreshIfNeeded(force: true)
                } label: {
                    HStack {
                        Text(place.name).font(.system(size: 12, weight: .medium))
                        Text(place.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text(String(format: "%.2f, %.2f", place.latitude, place.longitude)).font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4).padding(.horizontal, 8)
                    .background(WRowCard(radius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !compact {
                HStack(spacing: 6) {
                    Text("Or enter coordinates:").font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField("Name", text: $manualName).textFieldStyle(.roundedBorder).frame(width: 90)
                    TextField("Latitude", text: $lat).textFieldStyle(.roundedBorder).frame(width: 74)
                    TextField("Longitude", text: $lon).textFieldStyle(.roundedBorder).frame(width: 74)
                    Button("Set") {
                        guard let la = Double(lat.replacingOccurrences(of: ",", with: ".")),
                              let lo = Double(lon.replacingOccurrences(of: ",", with: ".")),
                              (-90...90).contains(la), (-180...180).contains(lo) else {
                            message = "Latitude must be −90…90 and longitude −180…180."
                            return
                        }
                        prefs.value.location = .init(name: manualName.isEmpty ? "My location" : manualName, latitude: la, longitude: lo,
                                                     timeZoneID: TimeZone.current.identifier)
                        message = nil
                        WWeather.shared.refreshIfNeeded(force: true)
                    }
                }
            }
        }
    }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard prefs.value.weatherOnline, !q.isEmpty else { return }
        searching = true
        message = nil
        Task {
            do {
                results = try await WWeather.search(q)
                if results.isEmpty { message = "No places found for “\(q)”." }
            } catch {
                message = "Search failed: \(error.localizedDescription)"
            }
            searching = false
        }
    }
}
