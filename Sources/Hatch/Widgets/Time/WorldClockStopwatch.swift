import AppKit
import SwiftUI

// MARK: - World clock

/// Per-instance list of time zone identifiers, stored in `WidgetStorage` under "zones".
@MainActor
enum WWorldZones {
    static let defaults = ["America/New_York", "Europe/London", "Asia/Tokyo", "Australia/Sydney"]

    static func zones(_ id: UUID) -> [TimeZone] {
        let raw = WidgetStorage.shared.get(id, "zones")
        let ids = raw.map { $0.split(separator: ",").map(String.init) } ?? defaults
        return ids.compactMap(TimeZone.init(identifier:))
    }

    static func set(_ id: UUID, _ zones: [TimeZone]) {
        WidgetStorage.shared.set(id, "zones", zones.map(\.identifier).joined(separator: ","))
    }

    static func city(_ tz: TimeZone) -> String {
        (tz.identifier.split(separator: "/").last.map(String.init) ?? tz.identifier).replacingOccurrences(of: "_", with: " ")
    }

    /// "+5h", "−3h 30m", "Same time".
    static func offset(_ tz: TimeZone, at date: Date) -> String {
        let diff = tz.secondsFromGMT(for: date) - TimeZone.current.secondsFromGMT(for: date)
        if diff == 0 { return "Same time" }
        let sign = diff > 0 ? "+" : "−"
        let h = abs(diff) / 3600, m = (abs(diff) % 3600) / 60
        return m == 0 ? "\(sign)\(h)h" : "\(sign)\(h)h \(m)m"
    }

    static func dayLabel(_ tz: TimeZone, at date: Date) -> String? {
        var cal = Calendar.current
        let local = cal.component(.day, from: date)
        cal.timeZone = tz
        let there = cal.component(.day, from: date)
        if there == local { return nil }
        return tz.secondsFromGMT(for: date) > TimeZone.current.secondsFromGMT(for: date) ? "Tomorrow" : "Yesterday"
    }

    static func isNight(_ tz: TimeZone, at date: Date) -> Bool {
        let h = WTime.components(date, timeZone: tz).h
        return h < 6 || h >= 19
    }
}

struct WWorldClock: View {
    let ctx: WidgetContext
    @ObservedObject private var storage = WidgetStorage.shared
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let m = WM(ctx)
        let count = m.isSmall ? 1 : (m.isWide ? 2 : 4)
        let zones = Array(WWorldZones.zones(ctx.instanceID).prefix(count))
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            WTile(ctx, padding: m.short * 0.08) {
                if zones.isEmpty {
                    WTileMessage(m: m, symbol: "globe", text: "Add a city")
                } else {
                    m.axis(spacing: m.short * 0.06) {
                        ForEach(zones, id: \.identifier) { tz in
                            cell(tz, date: tl.date, m: m)
                        }
                    }
                }
            }
        }
    }

    private func cell(_ tz: TimeZone, date: Date, m: WM) -> some View {
        let night = WWorldZones.isNight(tz, at: date)
        let parts = WTime.parts(date, use24: prefs.value.use24Hour, seconds: false, timeZone: tz)
        return VStack(spacing: m.short * 0.02) {
            HStack(spacing: 3) {
                Image(systemName: night ? "moon.fill" : "sun.max.fill")
                    .foregroundStyle(night ? Color.indigo : Color.orange)
                Text(WWorldZones.city(tz))
            }
            .font(m.font(0.13, .semibold))
            .lineLimit(1).minimumScaleFactor(0.6)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(parts.time).font(m.font(0.29, .semibold)).monospacedDigit()
                if let s = parts.suffix { Text(s).font(m.font(0.11, .bold)).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.5)
            Text(WWorldZones.dayLabel(tz, at: date) ?? WWorldZones.offset(tz, at: date))
                .font(m.font(0.11, .medium)).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: m.radius * 0.6, style: .continuous)
            .fill(night ? Color.indigo.opacity(0.12) : Color.orange.opacity(0.08)))
    }
}

struct WWorldClockExpanded: View {
    let ctx: WidgetContext
    @ObservedObject private var storage = WidgetStorage.shared
    @ObservedObject private var prefs = WidgetPrefs.store
    @State private var query = ""
    @State private var adding = false

    var body: some View {
        let zones = WWorldZones.zones(ctx.instanceID)
        WPopover("World Clock", symbol: "globe", color: .blue, subtitle: "Local: \(WWorldZones.city(.current))", accessory: {
            WCircleButton(symbol: adding ? "xmark" : "plus", size: 26) { adding.toggle(); query = "" }
        }) {
            if adding {
                VStack(spacing: 8) {
                    TextField("Search city or region", text: $query)
                        .textFieldStyle(.roundedBorder)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(results, id: \.self) { id in
                                Button {
                                    if let tz = TimeZone(identifier: id), !zones.contains(tz) {
                                        WWorldZones.set(ctx.instanceID, zones + [tz])
                                    }
                                    adding = false
                                } label: {
                                    HStack {
                                        Text(id.replacingOccurrences(of: "_", with: " ")).font(.system(size: 12))
                                        Spacer()
                                        if let tz = TimeZone(identifier: id) {
                                            Text(WWorldZones.offset(tz, at: Date())).font(.system(size: 11)).foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 5).padding(.horizontal, 8)
                                    .background(WRowCard(radius: 7))
                                }
                                .buttonStyle(WPressStyle())
                            }
                        }
                    }
                }
                .background(WKeyFocusEnabler())
            } else if zones.isEmpty {
                WPopoverMessage(symbol: "globe", title: "No cities yet", message: "Add the time zones you care about.",
                                buttonTitle: "Add City") { adding = true }
            } else {
                TimelineView(.periodic(from: .now, by: 10)) { tl in
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(zones, id: \.identifier) { tz in row(tz, zones: zones, date: tl.date) }
                        }
                    }
                    .scrollIndicators(.never)
                }
            }
        }
    }

    private var results: [String] {
        let all = TimeZone.knownTimeZoneIdentifiers
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.lowercased().replacingOccurrences(of: "_", with: " ").contains(q) }
    }

    private func row(_ tz: TimeZone, zones: [TimeZone], date: Date) -> some View {
        let night = WWorldZones.isNight(tz, at: date)
        return HStack(spacing: 10) {
            WAnalogFace(date: date, timeZone: tz, showSeconds: false).frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(WWorldZones.city(tz)).font(.system(size: 13, weight: .semibold))
                Text([WWorldZones.dayLabel(tz, at: date), WWorldZones.offset(tz, at: date)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: night ? "moon.fill" : "sun.max.fill").foregroundStyle(night ? Color.indigo : Color.orange)
                .font(.system(size: 11))
            Text(WTime.short(date, use24: prefs.value.use24Hour, timeZone: tz))
                .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
            Menu {
                Button("Move Up") { move(tz, -1, zones) }.disabled(zones.first == tz)
                Button("Move Down") { move(tz, 1, zones) }.disabled(zones.last == tz)
                Divider()
                Button("Remove", role: .destructive) { WWorldZones.set(ctx.instanceID, zones.filter { $0 != tz }) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 18, height: 20)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(8)
        .background(WRowCard())
    }

    private func move(_ tz: TimeZone, _ delta: Int, _ zones: [TimeZone]) {
        var z = zones
        guard let i = z.firstIndex(of: tz) else { return }
        let j = min(max(0, i + delta), z.count - 1)
        z.swapAt(i, j)
        WWorldZones.set(ctx.instanceID, z)
    }
}

// MARK: - Stopwatch

@MainActor
final class WStopwatch: ObservableObject {
    static let shared = WStopwatch()

    @Published private(set) var startDate: Date?
    @Published private(set) var accumulated: TimeInterval = 0
    @Published private(set) var laps: [TimeInterval] = []   // lap split totals

    var isRunning: Bool { startDate != nil }

    func elapsed(at now: Date = Date()) -> TimeInterval {
        accumulated + (startDate.map { now.timeIntervalSince($0) } ?? 0)
    }

    func toggle() {
        if let s = startDate {
            accumulated += Date().timeIntervalSince(s)
            startDate = nil
        } else {
            startDate = Date()
        }
    }

    func lapOrReset() {
        if isRunning {
            laps.insert(elapsed(), at: 0)
        } else {
            accumulated = 0
            laps = []
        }
    }

    /// Duration of lap i (0 = most recent).
    func lapDuration(_ i: Int) -> TimeInterval {
        laps[i] - (i + 1 < laps.count ? laps[i + 1] : 0)
    }
}

struct WStopwatchTile: View {
    let ctx: WidgetContext
    @ObservedObject private var sw = WStopwatch.shared

    var body: some View {
        let m = WM(ctx)
        TimelineView(.animation(minimumInterval: 0.05, paused: !sw.isRunning)) { tl in
            let t = sw.elapsed(at: tl.date)
            WTile(ctx, tint: sw.isRunning ? .orange : nil, padding: m.short * 0.1) {
                if m.isSmall {
                    VStack(spacing: m.short * 0.03) {
                        Image(systemName: "stopwatch.fill").font(m.font(0.2)).foregroundStyle(.orange)
                        Text(main(t)).font(m.font(0.26, .semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.5)
                        Text(String(format: ".%02d", Int((t * 100).truncatingRemainder(dividingBy: 100))))
                            .font(m.font(0.14, .medium)).monospacedDigit().foregroundStyle(.secondary)
                    }
                } else {
                    m.axis(spacing: m.pad) {
                        Text(WidgetFormat.stopwatch(t))
                            .font(m.font(m.horizontal ? (m.isLarge ? 0.4 : 0.3) : 0.22, .semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.4)
                            .frame(maxWidth: .infinity)
                        if m.isLarge, let last = sw.laps.first, m.horizontal {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Lap \(sw.laps.count)").font(m.font(0.13, .semibold)).foregroundStyle(.secondary)
                                Text(WidgetFormat.stopwatch(t - last)).font(m.font(0.17, .medium)).monospacedDigit()
                            }
                        }
                        HStack(spacing: m.short * 0.08) {
                            if m.isLarge || !m.horizontal {
                                WCircleButton(symbol: sw.isRunning ? "flag.fill" : "arrow.counterclockwise", size: m.short * 0.38) {
                                    sw.lapOrReset()
                                }
                            }
                            WCircleButton(symbol: sw.isRunning ? "pause.fill" : "play.fill", size: m.short * 0.44,
                                          tint: sw.isRunning ? .orange : .green, filled: true) { sw.toggle() }
                        }
                    }
                }
            }
        }
    }

    private func main(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d", s / 3600, (s % 3600) / 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct WStopwatchExpanded: View {
    @ObservedObject private var sw = WStopwatch.shared

    var body: some View {
        WPopover("Stopwatch", symbol: "stopwatch.fill", color: .orange) {
            VStack(spacing: 14) {
                TimelineView(.animation(minimumInterval: 0.03, paused: !sw.isRunning)) { tl in
                    Text(WidgetFormat.stopwatch(sw.elapsed(at: tl.date)))
                        .font(.system(size: 46, weight: .light, design: .rounded)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
                HStack(spacing: 40) {
                    WCircleButton(symbol: sw.isRunning ? "flag.fill" : "arrow.counterclockwise", size: 52,
                                  help: sw.isRunning ? "Lap" : "Reset") { sw.lapOrReset() }
                    WCircleButton(symbol: sw.isRunning ? "pause.fill" : "play.fill", size: 52,
                                  tint: sw.isRunning ? .orange : .green, filled: true) { sw.toggle() }
                }
                if sw.laps.isEmpty {
                    Text("Laps appear here").font(.system(size: 12)).foregroundStyle(.tertiary).padding(.top, 20)
                    Spacer()
                } else {
                    let durations = sw.laps.indices.map(sw.lapDuration)
                    let fastest = durations.count > 1 ? durations.min() : nil
                    let slowest = durations.count > 1 ? durations.max() : nil
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(durations.enumerated()), id: \.offset) { i, d in
                                HStack {
                                    Text("Lap \(sw.laps.count - i)")
                                    Spacer()
                                    Text(WidgetFormat.stopwatch(d)).monospacedDigit()
                                }
                                .font(.system(size: 13))
                                .foregroundStyle(d == fastest ? Color.green : (d == slowest ? Color.red : Color.primary))
                                .padding(.vertical, 6)
                                Divider().opacity(0.5)
                            }
                        }
                    }
                }
            }
        }
    }
}
