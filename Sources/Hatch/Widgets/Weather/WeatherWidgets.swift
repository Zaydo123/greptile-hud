import AppKit
import SwiftUI

@MainActor
enum WWeatherWidgets {
    static func register() {
        wRegister("weather.current", "Weather", WCat.weather, symbol: "cloud.sun.fill",
                  summary: "Current conditions from Open-Meteo (online, off until you allow it).",
                  sizes: [.small, .wide, .large], network: true,
                  view: { WWeatherTile(ctx: $0) }, expanded: { _ in WWeatherExpanded() })
        wRegister("weather.forecast", "Weekly Forecast", WCat.weather, symbol: "calendar.day.timeline.left",
                  summary: "The next days' highs, lows and conditions (online, off until you allow it).",
                  sizes: [.small, .wide, .large], defaultSize: .wide, network: true,
                  view: { WForecastTile(ctx: $0) }, expanded: { _ in WWeatherExpanded() })
        wRegister("weather.sun", "Sun Cycle", WCat.weather, symbol: "sun.horizon.fill",
                  summary: "Sunrise, sunset, golden hour and day length — calculated on your Mac from your location.",
                  sizes: [.small, .wide, .large], defaultSize: .wide,
                  view: { WSunTile(ctx: $0) }, expanded: { _ in WSunExpanded() })
    }
}

/// Weather data to show, or the reason there is none.
@MainActor
private enum WWeatherState {
    case off, noLocation, loading, ready(WWeatherData)

    static func current(preview: Bool) -> WWeatherState {
        let p = WidgetPrefs.current
        if let d = WWeather.shared.data, p.weatherOnline, p.location != nil { return .ready(d) }
        if preview { return .ready(.sample) }
        if !p.weatherOnline { return .off }
        if p.location == nil { return .noLocation }
        if let d = WWeather.shared.data { return .ready(d) }
        return .loading
    }
}

private struct WWeatherIcon: View {
    let code: Int
    var isDay = true
    var size: CGFloat

    var body: some View {
        Image(systemName: WidgetWeatherCode.describe(code, isDay: isDay).symbol)
            .symbolRenderingMode(.multicolor)
            .font(.system(size: size))
    }
}

private struct WWeatherEmpty: View {
    let m: WM
    let state: WWeatherState

    var body: some View {
        switch state {
        case .off: WTileMessage(m: m, symbol: "cloud.sun", text: "Weather off (online)")
        case .noLocation: WTileMessage(m: m, symbol: "mappin.slash", text: "Set location")
        default: WTileMessage(m: m, symbol: "cloud", text: "Loading…")
        }
    }
}

struct WWeatherTile: View {
    let ctx: WidgetContext
    @ObservedObject private var weather = WWeather.shared
    @ObservedObject private var prefs = WidgetPrefs.store
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        let state = WWeatherState.current(preview: preview)
        let f = prefs.value.fahrenheit
        WTile(ctx, padding: m.short * 0.1) {
            if case .ready(let d) = state {
                let c = d.current
                let today = d.daily.first
                if m.isSmall {
                    VStack(spacing: m.short * 0.02) {
                        WWeatherIcon(code: c.code, isDay: c.isDay, size: m.short * 0.32)
                        Text(WidgetFormat.temperature(c.temp, fahrenheit: f)).font(m.font(0.26, .semibold)).monospacedDigit()
                    }
                } else {
                    m.axis(spacing: m.pad) {
                        WWeatherIcon(code: c.code, isDay: c.isDay, size: m.short * 0.42)
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: 0) {
                            Text(WidgetFormat.temperature(c.temp, fahrenheit: f)).font(m.font(0.3, .semibold)).monospacedDigit()
                            Text(WidgetWeatherCode.describe(c.code, isDay: c.isDay).text).font(m.font(0.12, .medium))
                                .foregroundStyle(.secondary)
                            if let today {
                                Text("H \(WidgetFormat.temperature(today.max, fahrenheit: f))  L \(WidgetFormat.temperature(today.min, fahrenheit: f))")
                                    .font(m.font(0.11, .medium)).foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.6)
                        if m.isLarge {
                            Spacer(minLength: 0)
                            ForEach(d.upcomingHours(from: Date(), count: m.horizontal ? 4 : 3), id: \.time) { h in
                                VStack(spacing: m.short * 0.03) {
                                    Text(hourLabel(h.time, tz: d.timeZone)).font(m.font(0.11, .semibold)).foregroundStyle(.secondary)
                                    WWeatherIcon(code: h.code, isDay: h.isDay, size: m.short * 0.2)
                                    Text(WidgetFormat.temperature(h.temp, fahrenheit: f)).font(m.font(0.13, .semibold)).monospacedDigit()
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            } else {
                WWeatherEmpty(m: m, state: state)
            }
        }
        .wSubscribe(weather)
    }

    private func hourLabel(_ d: Date, tz: TimeZone) -> String {
        WTime.formatter(prefs.value.use24Hour ? "HH" : "ha", timeZone: tz).string(from: d).lowercased()
    }
}

struct WForecastTile: View {
    let ctx: WidgetContext
    @ObservedObject private var weather = WWeather.shared
    @ObservedObject private var prefs = WidgetPrefs.store
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        let state = WWeatherState.current(preview: preview)
        let f = prefs.value.fahrenheit
        WTile(ctx, padding: m.short * 0.09) {
            if case .ready(let d) = state {
                let days = d.daily.filter { Calendar.current.startOfDay(for: $0.date) >= Calendar.current.startOfDay(for: Date()) }
                let count = m.isSmall ? 1 : (m.isWide ? 3 : 7)
                let allMin = days.prefix(count).map(\.min).min() ?? 0
                let allMax = days.prefix(count).map(\.max).max() ?? 1
                m.axis(spacing: m.short * 0.04) {
                    ForEach(days.prefix(count), id: \.date) { day in
                        dayView(day, m: m, f: f, lo: allMin, hi: allMax, tz: d.timeZone, single: count == 1)
                    }
                }
            } else {
                WWeatherEmpty(m: m, state: state)
            }
        }
        .wSubscribe(weather)
    }

    @ViewBuilder
    private func dayView(_ day: WWeatherData.Day, m: WM, f: Bool, lo: Double, hi: Double, tz: TimeZone, single: Bool) -> some View {
        let name = Calendar.current.isDateInToday(day.date) ? "Today" : WTime.formatter("EEE", timeZone: tz).string(from: day.date)
        if m.horizontal || single {
            VStack(spacing: m.short * 0.03) {
                Text(single ? name.uppercased() : name).font(m.font(0.12, .bold)).foregroundStyle(.secondary)
                WWeatherIcon(code: day.code, size: m.short * (single ? 0.26 : 0.2))
                HStack(spacing: 2) {
                    Text(WidgetFormat.temperature(day.max, fahrenheit: f)).font(m.font(0.14, .semibold))
                    Text(WidgetFormat.temperature(day.min, fahrenheit: f)).font(m.font(0.12, .medium)).foregroundStyle(.secondary)
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: m.short * 0.03) {
                Text(name.prefix(2)).font(m.font(0.12, .bold)).foregroundStyle(.secondary)
                    .frame(width: m.short * 0.22, alignment: .leading)
                WWeatherIcon(code: day.code, size: m.short * 0.16)
                Spacer(minLength: 0)
                Text(WidgetFormat.temperature(day.max, fahrenheit: f)).font(m.font(0.14, .semibold)).monospacedDigit()
                    .fixedSize()
            }
            .lineLimit(1)
            .frame(maxHeight: .infinity)
        }
    }
}

struct WWeatherExpanded: View {
    @ObservedObject private var weather = WWeather.shared
    @ObservedObject private var prefs = WidgetPrefs.store
    @Environment(\.wPreview) private var preview

    var body: some View {
        let state = WWeatherState.current(preview: preview)
        let f = prefs.value.fahrenheit
        WPopover(prefs.value.location?.name ?? "Weather", symbol: "cloud.sun.fill", color: .cyan,
                 subtitle: subtitle(state), accessory: {
            if case .ready = state, !preview {
                WCircleButton(symbol: weather.loading ? "hourglass" : "arrow.clockwise", size: 26, help: "Refresh") {
                    weather.refreshIfNeeded(force: true)
                }
            }
        }) {
            switch state {
            case .off:
                VStack(spacing: 10) {
                    WPopoverMessage(symbol: "cloud.sun", title: "Weather is off",
                                    message: "Weather uses the free Open-Meteo service (online). Hatch sends only the coordinates you choose — no account, no location services.",
                                    buttonTitle: "Allow Online Weather") { prefs.value.weatherOnline = true }
                }
            case .noLocation:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Choose a location").font(.system(size: 13, weight: .semibold))
                    WLocationPicker(compact: true)
                    Spacer()
                }
                .background(WKeyFocusEnabler())
            case .loading:
                WPopoverMessage(symbol: "cloud", title: weather.lastError == nil ? "Loading weather…" : "Weather unavailable",
                                message: weather.lastError)
            case .ready(let d):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        WWeatherIcon(code: d.current.code, isDay: d.current.isDay, size: 44)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(WidgetFormat.temperature(d.current.temp, fahrenheit: f))
                                .font(.system(size: 36, weight: .semibold, design: .rounded))
                            Text(WidgetWeatherCode.describe(d.current.code, isDay: d.current.isDay).text)
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Label("Feels \(WidgetFormat.temperature(d.current.apparent, fahrenheit: f))", systemImage: "thermometer.medium")
                            Label("\(Int(d.current.humidity))%", systemImage: "humidity.fill")
                            Label(wind(d.current.wind), systemImage: "wind")
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 0) {
                        ForEach(d.upcomingHours(from: Date(), count: 6), id: \.time) { h in
                            VStack(spacing: 4) {
                                Text(WTime.formatter(prefs.value.use24Hour ? "HH:mm" : "ha", timeZone: d.timeZone).string(from: h.time).lowercased())
                                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                WWeatherIcon(code: h.code, isDay: h.isDay, size: 16)
                                Text(WidgetFormat.temperature(h.temp, fahrenheit: f)).font(.system(size: 12, weight: .medium))
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.vertical, 8).background(WRowCard())
                    let lo = d.daily.map(\.min).min() ?? 0, hi = d.daily.map(\.max).max() ?? 1
                    VStack(spacing: 3) {
                        ForEach(d.daily.prefix(7), id: \.date) { day in
                            HStack(spacing: 8) {
                                Text(Calendar.current.isDateInToday(day.date) ? "Today" : WTime.formatter("EEE", timeZone: d.timeZone).string(from: day.date))
                                    .font(.system(size: 12, weight: .medium)).frame(width: 42, alignment: .leading)
                                WWeatherIcon(code: day.code, size: 14).frame(width: 22)
                                Text(day.precip.map { $0 >= 20 ? "\($0)%" : "" } ?? "").font(.system(size: 10)).foregroundStyle(.cyan)
                                    .frame(width: 30, alignment: .leading)
                                Text(WidgetFormat.temperature(day.min, fahrenheit: f)).font(.system(size: 12)).foregroundStyle(.secondary)
                                    .frame(width: 30, alignment: .trailing)
                                GeometryReader { g in
                                    let span = max(1, hi - lo)
                                    Capsule().fill(Color.primary.opacity(0.1))
                                        .overlay(alignment: .leading) {
                                            Capsule().fill(LinearGradient(colors: [.cyan, .yellow, .orange], startPoint: .leading, endPoint: .trailing))
                                                .frame(width: max(6, g.size.width * (day.max - day.min) / span))
                                                .offset(x: g.size.width * (day.min - lo) / span)
                                        }
                                }
                                .frame(height: 4)
                                Text(WidgetFormat.temperature(day.max, fahrenheit: f)).font(.system(size: 12, weight: .medium))
                                    .frame(width: 30, alignment: .trailing)
                            }
                        }
                    }
                }
            }
        }
        .wSubscribe(weather)
    }

    private func subtitle(_ state: WWeatherState) -> String {
        guard case .ready(let d) = state else { return "Open-Meteo · online" }
        if preview && WWeather.shared.data == nil { return "Sample data" }
        return "Updated \(d.fetched.formatted(.relative(presentation: .named))) · Open-Meteo"
    }

    private func wind(_ kmh: Double) -> String {
        Locale.current.measurementSystem == .us ? "\(Int((kmh / 1.609).rounded())) mph" : "\(Int(kmh.rounded())) km/h"
    }
}

// MARK: - Sun cycle (local)

@MainActor
private enum WSun {
    static func location(preview: Bool) -> WidgetPreferences.Location? {
        if let l = WidgetPrefs.current.location { return l }
        return preview ? .init(name: "Lisbon", latitude: 38.72, longitude: -9.14, timeZoneID: "Europe/Lisbon") : nil
    }
}

/// Elevation curve for the whole day with the horizon, golden-hour band and the sun's position.
struct WSunArc: View {
    let date: Date
    let latitude: Double
    let longitude: Double
    let timeZone: TimeZone
    var lineWidth: CGFloat = 1.5
    var showHorizonLabels = false

    var body: some View {
        Canvas { gc, size in
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            let start = cal.startOfDay(for: date)
            let samples = 96
            let elevations = (0...samples).map { i in
                WidgetSolar.elevation(at: start.addingTimeInterval(Double(i) * 86_400 / Double(samples)), latitude: latitude, longitude: longitude)
            }
            let maxAbs = max(20, elevations.map(abs).max() ?? 60)
            let horizonY = size.height * 0.62
            func y(_ e: Double) -> CGFloat {
                e >= 0 ? horizonY - CGFloat(e / maxAbs) * (horizonY - lineWidth * 3) : horizonY - CGFloat(e / maxAbs) * (size.height - horizonY - lineWidth)
            }
            func x(_ i: Int) -> CGFloat { CGFloat(i) / CGFloat(samples) * size.width }
            var curve = Path()
            for (i, e) in elevations.enumerated() {
                let p = CGPoint(x: x(i), y: y(e))
                if i == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
            }
            // Daylight fill.
            var fill = curve
            fill.addLine(to: CGPoint(x: size.width, y: horizonY))
            fill.addLine(to: CGPoint(x: 0, y: horizonY))
            fill.closeSubpath()
            gc.drawLayer { layer in
                layer.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: horizonY)))
                layer.fill(fill, with: .linearGradient(Gradient(colors: [Color.yellow.opacity(0.45), Color.orange.opacity(0.15)]),
                                                       startPoint: .zero, endPoint: CGPoint(x: 0, y: horizonY)))
            }
            // Golden hour band (0…6°).
            let band = Path(CGRect(x: 0, y: y(WidgetSolar.goldenHour), width: size.width, height: horizonY - y(WidgetSolar.goldenHour)))
            gc.fill(band, with: .color(Color.orange.opacity(0.12)))
            // Horizon.
            gc.stroke(Path { $0.move(to: CGPoint(x: 0, y: horizonY)); $0.addLine(to: CGPoint(x: size.width, y: horizonY)) },
                      with: .color(Color.primary.opacity(0.3)), lineWidth: max(0.5, lineWidth * 0.6))
            gc.stroke(curve, with: .color(Color.orange.opacity(0.9)), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            // The sun now.
            let frac = min(1, max(0, date.timeIntervalSince(start) / 86_400))
            let e = WidgetSolar.elevation(at: date, latitude: latitude, longitude: longitude)
            let sun = CGPoint(x: CGFloat(frac) * size.width, y: y(e))
            let r = max(2.5, lineWidth * 2.2)
            gc.fill(Path(ellipseIn: CGRect(x: sun.x - r * 1.7, y: sun.y - r * 1.7, width: r * 3.4, height: r * 3.4)),
                    with: .color((e > 0 ? Color.yellow : Color.indigo).opacity(0.3)))
            gc.fill(Path(ellipseIn: CGRect(x: sun.x - r, y: sun.y - r, width: r * 2, height: r * 2)),
                    with: .color(e > 0 ? Color.orange : Color.indigo))
        }
    }
}

private func wSunTime(_ d: Date?, tz: TimeZone, use24: Bool) -> String {
    guard let d else { return "—" }
    return WTime.short(d, use24: use24, timeZone: tz)
}

struct WSunTile: View {
    let ctx: WidgetContext
    @ObservedObject private var prefs = WidgetPrefs.store
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        TimelineView(.everyMinute) { tl in
            WTile(ctx, padding: m.short * 0.09) {
                if let loc = WSun.location(preview: preview) {
                    let tz = loc.timeZone
                    let day = WidgetSolar.day(for: tl.date, latitude: loc.latitude, longitude: loc.longitude, timeZone: tz)
                    let use24 = prefs.value.use24Hour
                    let next = nextEvent(day, now: tl.date)
                    if m.isSmall {
                        VStack(spacing: m.short * 0.02) {
                            WSunArc(date: tl.date, latitude: loc.latitude, longitude: loc.longitude, timeZone: tz, lineWidth: m.short * 0.025)
                            HStack(spacing: 2) {
                                Image(systemName: next.symbol).foregroundStyle(.orange)
                                Text(next.date.map { WTime.parts($0, use24: use24, seconds: false, timeZone: tz).time } ?? "—").monospacedDigit()
                            }
                            .font(m.font(0.13, .semibold)).lineLimit(1).minimumScaleFactor(0.5)
                        }
                    } else {
                        m.axis(spacing: m.pad) {
                            WSunArc(date: tl.date, latitude: loc.latitude, longitude: loc.longitude, timeZone: tz, lineWidth: m.short * 0.03)
                                .frame(width: m.horizontal ? m.short * (m.isLarge ? 1.6 : 1.0) : nil,
                                       height: m.horizontal ? nil : m.short * 0.8)
                            VStack(alignment: .leading, spacing: m.short * 0.03) {
                                row("sunrise.fill", wSunTime(day.sunrise, tz: tz, use24: use24), m: m)
                                row("sunset.fill", wSunTime(day.sunset, tz: tz, use24: use24), m: m)
                                if !m.horizontal || m.isLarge {
                                    row("hourglass", WidgetFormatShort.hoursMinutes(day.dayLength), m: m)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if m.isLarge && m.horizontal {
                                VStack(alignment: .leading, spacing: m.short * 0.03) {
                                    Text("GOLDEN HOUR").font(m.font(0.1, .bold)).foregroundStyle(.orange)
                                    Text(wSunTime(day.eveningGoldenStart, tz: tz, use24: use24)).font(m.font(0.16, .semibold)).monospacedDigit()
                                    Text(loc.name).font(m.font(0.11, .medium)).foregroundStyle(.secondary)
                                }
                                .lineLimit(1).minimumScaleFactor(0.6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                } else {
                    WTileMessage(m: m, symbol: "sun.horizon", text: "Set location")
                }
            }
        }
    }

    private func row(_ symbol: String, _ text: String, m: WM) -> some View {
        HStack(spacing: m.short * 0.05) {
            Image(systemName: symbol).symbolRenderingMode(.multicolor).frame(width: m.short * 0.2)
            Text(text).monospacedDigit()
        }
        .font(m.font(0.15, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
    }

    private func nextEvent(_ day: WidgetSolar.Day, now: Date) -> (symbol: String, date: Date?) {
        if let r = day.sunrise, now < r { return ("sunrise.fill", r) }
        if let s = day.sunset, now < s { return ("sunset.fill", s) }
        if day.polar == .alwaysUp { return ("sun.max.fill", nil) }
        if day.polar == .alwaysDown { return ("moon.fill", nil) }
        return ("sunrise.fill", day.sunrise)
    }
}

struct WSunExpanded: View {
    @ObservedObject private var prefs = WidgetPrefs.store
    @Environment(\.wPreview) private var preview

    var body: some View {
        TimelineView(.everyMinute) { tl in
            if let loc = WSun.location(preview: preview) {
                let tz = loc.timeZone
                let use24 = prefs.value.use24Hour
                let day = WidgetSolar.day(for: tl.date, latitude: loc.latitude, longitude: loc.longitude, timeZone: tz)
                let yesterday = WidgetSolar.day(for: tl.date.addingTimeInterval(-86_400), latitude: loc.latitude, longitude: loc.longitude, timeZone: tz)
                let delta = day.dayLength - yesterday.dayLength
                WPopover("Sun Cycle", symbol: "sun.horizon.fill", color: .orange, subtitle: "\(loc.name) · calculated locally") {
                    VStack(alignment: .leading, spacing: 10) {
                        WSunArc(date: tl.date, latitude: loc.latitude, longitude: loc.longitude, timeZone: tz, lineWidth: 2.2)
                            .frame(height: 64)
                            .padding(6).background(WRowCard())
                        HStack {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Day length").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                Text(WidgetFormatShort.hoursMinutes(day.dayLength)).font(.system(size: 18, weight: .semibold, design: .rounded))
                            }
                            Spacer()
                            if day.polar == nil {
                                Text((delta >= 0 ? "+" : "−") + "\(Int(abs(delta) / 60))m \(Int(abs(delta).truncatingRemainder(dividingBy: 60)))s vs yesterday")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            } else {
                                Text(day.polar == .alwaysUp ? "Midnight sun" : "Polar night").font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.orange)
                            }
                        }
                        VStack(spacing: 3) {
                            line("sun.haze.fill", "Dawn (civil)", day.civilDawn, tz, use24)
                            line("sunrise.fill", "Sunrise", day.sunrise, tz, use24)
                            line("camera.aperture", "Golden hour ends", day.morningGoldenEnd, tz, use24)
                            line("sun.max.fill", "Solar noon", day.solarNoon, tz, use24)
                            line("camera.aperture", "Golden hour begins", day.eveningGoldenStart, tz, use24)
                            line("sunset.fill", "Sunset", day.sunset, tz, use24)
                            line("moon.haze.fill", "Dusk (civil)", day.civilDusk, tz, use24)
                        }
                        .padding(10).background(WRowCard())
                    }
                }
            } else {
                WPopover("Sun Cycle", symbol: "sun.horizon.fill", color: .orange) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sunrise and sunset are calculated on your Mac. Enter coordinates (works offline) or search for a city.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        WLocationPicker(compact: true)
                        WSunManualEntry()
                        Spacer()
                    }
                    .background(WKeyFocusEnabler())
                }
            }
        }
    }

    private func line(_ symbol: String, _ title: String, _ date: Date?, _ tz: TimeZone, _ use24: Bool) -> some View {
        HStack {
            Image(systemName: symbol).symbolRenderingMode(.multicolor).frame(width: 20)
            Text(title).font(.system(size: 12))
            Spacer()
            Text(wSunTime(date, tz: tz, use24: use24)).font(.system(size: 12, weight: .medium)).monospacedDigit()
        }
    }
}

/// Compact lat/lon entry for the popover (the Settings pane has the full picker).
private struct WSunManualEntry: View {
    @ObservedObject private var prefs = WidgetPrefs.store
    @State private var lat = ""
    @State private var lon = ""

    var body: some View {
        HStack(spacing: 6) {
            TextField("Latitude", text: $lat).textFieldStyle(.roundedBorder)
            TextField("Longitude", text: $lon).textFieldStyle(.roundedBorder)
            Button("Set") {
                guard let la = Double(lat.replacingOccurrences(of: ",", with: ".")),
                      let lo = Double(lon.replacingOccurrences(of: ",", with: ".")),
                      (-90...90).contains(la), (-180...180).contains(lo) else { return }
                prefs.value.location = .init(name: "My location", latitude: la, longitude: lo, timeZoneID: TimeZone.current.identifier)
            }
        }
    }
}
