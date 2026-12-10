import AppKit
import SwiftUI

@MainActor
enum WTimeWidgets {
    static func register() {
        wRegister("clock.digital", "Digital Clock", WCat.time, symbol: "clock.fill",
                  summary: "Big, clear time with the date. Honours 24-hour and seconds settings.",
                  sizes: [.small, .wide, .large], view: { WDigitalClock(ctx: $0) })
        wRegister("clock.flip", "Flip Clock", WCat.time, symbol: "rectangle.split.2x1.fill",
                  summary: "Retro split-flap digits that flip as time passes.",
                  sizes: [.small, .wide, .large], defaultSize: .wide, view: { WFlipClock(ctx: $0) })
        wRegister("clock.analog", "Analog Clock", WCat.time, symbol: "clock",
                  summary: "A classic clock face with hour, minute and second hands.",
                  sizes: [.small, .wide], view: { WAnalogClock(ctx: $0) })
        wRegister("clock.rings", "Ring Clock", WCat.time, symbol: "circle.circle",
                  summary: "Hours, minutes and seconds as concentric rings.",
                  sizes: [.small, .wide], view: { WRingClock(ctx: $0) })
        wRegister("clock.pixel", "Pixel Clock", WCat.time, symbol: "circle.grid.3x3.fill",
                  summary: "Dot-matrix LED digits.",
                  sizes: [.small, .wide, .large], defaultSize: .wide, view: { WPixelClock(ctx: $0) })
        wRegister("clock.world", "World Clock", WCat.time, symbol: "globe",
                  summary: "Time in other cities. Choose the time zones for each placed widget.",
                  sizes: [.small, .wide, .large], defaultSize: .wide,
                  view: { WWorldClock(ctx: $0) }, expanded: { WWorldClockExpanded(ctx: $0) })
        wRegister("time.dayprogress", "Day Progress", WCat.time, symbol: "chart.pie.fill",
                  summary: "How much of today has passed.",
                  sizes: [.small, .wide], view: { WDayProgress(ctx: $0) })
        wRegister("time.date", "Date", WCat.time, symbol: "calendar",
                  summary: "Weekday and day number, like the Calendar icon.",
                  sizes: [.small, .wide], view: { WDateTile(ctx: $0) })
        wRegister("time.stopwatch", "Stopwatch", WCat.time, symbol: "stopwatch.fill",
                  summary: "Start, stop and lap timing.",
                  sizes: [.small, .wide, .large],
                  view: { WStopwatchTile(ctx: $0) }, expanded: { _ in WStopwatchExpanded() })
    }
}

// MARK: - Digital

struct WDigitalClock: View {
    let ctx: WidgetContext
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let m = WM(ctx)
        let p = prefs.value
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let parts = WTime.parts(tl.date, use24: p.use24Hour, seconds: p.showSeconds)
            WTile(ctx) {
                if m.isSmall {
                    VStack(spacing: m.short * 0.02) {
                        Text(WTime.formatter("EEE").string(from: tl.date).uppercased())
                            .font(m.font(0.14, .bold)).foregroundStyle(.red)
                        timeText(parts.time, size: p.showSeconds ? 0.24 : 0.34, m: m)
                        if let s = parts.suffix {
                            Text(s).font(m.font(0.13, .semibold)).foregroundStyle(.secondary)
                        }
                    }
                } else if m.horizontal && !m.isLarge {
                    VStack(spacing: 0) {
                        HStack(alignment: .firstTextBaseline, spacing: m.short * 0.04) {
                            timeText(parts.time, size: p.showSeconds ? 0.36 : 0.44, m: m)
                            if let s = parts.suffix { Text(s).font(m.font(0.15, .semibold)).foregroundStyle(.secondary) }
                        }
                        Text(WTime.template("EEEMMMd").string(from: tl.date))
                            .font(m.font(0.15, .medium)).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                } else if m.horizontal {
                    HStack(alignment: .center, spacing: m.pad) {
                        HStack(alignment: .firstTextBaseline, spacing: m.short * 0.04) {
                            timeText(parts.time, size: 0.56, m: m)
                            if let s = parts.suffix { Text(s).font(m.font(0.16, .semibold)).foregroundStyle(.secondary) }
                        }
                        .layoutPriority(1)
                        if m.isLarge {
                            Spacer(minLength: 0)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(WTime.formatter("EEEE").string(from: tl.date))
                                    .font(m.font(0.2, .semibold)).foregroundStyle(.red)
                                Text(WTime.template("MMMMd").string(from: tl.date))
                                    .font(m.font(0.2, .medium)).foregroundStyle(.secondary)
                            }
                            .lineLimit(1).minimumScaleFactor(0.6)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: m.short * 0.06) {
                        Text(WTime.formatter("EEE").string(from: tl.date).uppercased())
                            .font(m.font(0.16, .bold)).foregroundStyle(.red)
                        let hm = parts.time.split(separator: ":").map(String.init)
                        ForEach(Array(hm.enumerated()), id: \.offset) { i, part in
                            Text(part).font(m.font(i == 2 ? 0.3 : 0.42, .semibold)).monospacedDigit()
                                .foregroundStyle(i == 2 ? .secondary : .primary)
                        }
                        if let s = parts.suffix { Text(s).font(m.font(0.15, .semibold)).foregroundStyle(.secondary) }
                        if m.isLarge {
                            Text(WTime.template("MMMd").string(from: tl.date))
                                .font(m.font(0.16, .medium)).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.5)
                }
            }
        }
    }

    private func timeText(_ s: String, size: CGFloat, m: WM) -> some View {
        Text(s).font(m.font(size, .semibold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.4)
            .contentTransition(.numericText())
    }
}

// MARK: - Flip

struct WFlipClock: View {
    let ctx: WidgetContext
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let m = WM(ctx)
        let p = prefs.value
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let c = WTime.components(tl.date)
            let hour = p.use24Hour ? c.h : (c.h % 12 == 0 ? 12 : c.h % 12)
            let hh = p.use24Hour ? String(format: "%02d", hour) : String(hour)
            let mm = String(format: "%02d", c.m)
            let ss = String(format: "%02d", c.s)
            let showSec = m.isLarge || (p.showSeconds && !m.isSmall)
            let groups = showSec ? [hh, mm, ss] : [hh, mm]
            WTile(ctx, padding: m.short * 0.1) {
                if m.isSmall {
                    VStack(spacing: m.short * 0.04) {
                        pairRow(hh, m: m, height: m.short * 0.37)
                        pairRow(mm, m: m, height: m.short * 0.37)
                    }
                } else {
                    let digits = CGFloat(groups.reduce(0) { $0 + $1.count })
                    let colons = CGFloat(groups.count - 1)
                    let usable = (m.horizontal ? m.w : m.h) - m.short * 0.2
                    let fit = m.horizontal
                        ? usable / (digits * 0.74 + colons * 0.24 + colons * 0.12)
                        : (m.h - m.short * 0.2) / (CGFloat(groups.count) * 1.08)
                    let h = min(m.horizontal ? m.short * 0.72 : m.short * 0.5, fit)
                    m.axis(spacing: h * 0.06) {
                        ForEach(Array(groups.enumerated()), id: \.offset) { i, g in
                            if i > 0 && m.horizontal { colon(m: m, h: h) }
                            pairRow(g, m: m, height: h)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if !p.use24Hour, m.horizontal {
                            Text(c.h < 12 ? "AM" : "PM").font(m.font(0.11, .bold)).foregroundStyle(.secondary)
                                .offset(x: m.short * 0.06, y: -m.short * 0.1)
                        }
                    }
                }
            }
        }
    }

    private func pairRow(_ s: String, m: WM, height: CGFloat) -> some View {
        HStack(spacing: height * 0.06) {
            ForEach(Array(s.enumerated()), id: \.offset) { _, ch in
                WFlipDigit(value: String(ch), height: height)
            }
        }
    }

    private func colon(m: WM, h: CGFloat) -> some View {
        VStack(spacing: h * 0.22) {
            Circle().frame(width: h * 0.09, height: h * 0.09)
            Circle().frame(width: h * 0.09, height: h * 0.09)
        }
        .foregroundStyle(.secondary)
    }
}

/// One split-flap card. When `value` changes the top flap falls, then the bottom flap lands.
struct WFlipDigit: View {
    let value: String
    let height: CGFloat
    @State private var current: String
    @State private var previous: String
    @State private var topAngle: Double = -90
    @State private var bottomAngle: Double = 0

    init(value: String, height: CGFloat) {
        self.value = value
        self.height = height
        _current = State(initialValue: value)
        _previous = State(initialValue: value)
    }

    private var width: CGFloat { height * 0.68 }

    var body: some View {
        VStack(spacing: max(0.5, height * 0.02)) {
            ZStack {
                half(current, top: true)
                half(previous, top: true)
                    .rotation3DEffect(.degrees(topAngle), axis: (1, 0, 0), anchor: .bottom, perspective: 0.45)
            }
            ZStack {
                half(previous, top: false)
                half(current, top: false)
                    .rotation3DEffect(.degrees(bottomAngle), axis: (1, 0, 0), anchor: .top, perspective: 0.45)
            }
        }
        .compatOnChange(of: value) { old, new in
            previous = old
            current = new
            if Appearance.current.reduceMotion { previous = new; return }
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { topAngle = 0; bottomAngle = 90 }
            DispatchQueue.main.async {
                withAnimation(.easeIn(duration: 0.16)) { topAngle = -90 }
                withAnimation(.easeOut(duration: 0.2).delay(0.16)) { bottomAngle = 0 }
            }
        }
    }

    private func half(_ s: String, top: Bool) -> some View {
        card(s)
            .frame(width: width, height: height)
            .frame(width: width, height: height / 2, alignment: top ? .top : .bottom)
            .clipped()
            .overlay(alignment: top ? .top : .bottom) {
                // Subtle shading so the halves read as separate flaps.
                LinearGradient(colors: [.black.opacity(top ? 0 : 0.10), .black.opacity(top ? 0.10 : 0)],
                               startPoint: .top, endPoint: .bottom)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: top ? height * 0.12 : 1.5, bottomLeadingRadius: top ? 1.5 : height * 0.12,
                                              bottomTrailingRadius: top ? 1.5 : height * 0.12, topTrailingRadius: top ? height * 0.12 : 1.5,
                                              style: .continuous))
    }

    private func card(_ s: String) -> some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.2), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
            Text(s == " " ? "" : s)
                .font(.system(size: height * 0.78, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color(white: 0.95))
        }
    }
}

// MARK: - Analog

struct WAnalogFace: View {
    let date: Date
    var timeZone: TimeZone = .current
    var showSeconds = true

    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width, geo.size.height)
            let c = WTime.components(date, timeZone: timeZone)
            let sec = Double(c.s)
            let min = Double(c.m) + sec / 60
            let hr = Double(c.h % 12) + min / 60
            ZStack {
                Circle().fill(Color.primary.opacity(0.06))
                Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: max(0.5, d * 0.015))
                ForEach(0..<60, id: \.self) { i in
                    let major = i % 5 == 0
                    if major || d > 70 {
                        Capsule()
                            .fill(Color.primary.opacity(major ? 0.75 : 0.25))
                            .frame(width: max(0.6, d * (major ? 0.028 : 0.01)), height: d * (major ? 0.08 : 0.035))
                            .offset(y: -d * 0.41)
                            .rotationEffect(.degrees(Double(i) * 6))
                    }
                }
                hand(width: d * 0.05, length: d * 0.25, angle: hr * 30, color: .primary)
                hand(width: d * 0.035, length: d * 0.37, angle: min * 6, color: .primary)
                if showSeconds {
                    hand(width: max(0.7, d * 0.014), length: d * 0.42, angle: sec * 6, color: .orange, tail: d * 0.08)
                }
                Circle().fill(showSeconds ? Color.orange : Color.primary).frame(width: d * 0.07, height: d * 0.07)
                Circle().fill(Color(nsColor: .windowBackgroundColor)).frame(width: d * 0.025, height: d * 0.025)
            }
            .frame(width: d, height: d)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    private func hand(width: CGFloat, length: CGFloat, angle: Double, color: Color, tail: CGFloat = 0) -> some View {
        Capsule()
            .fill(color)
            .frame(width: width, height: length + tail)
            .offset(y: -(length - tail) / 2)
            .rotationEffect(.degrees(angle))
            .shadow(color: .black.opacity(0.2), radius: width * 0.4, y: width * 0.2)
    }
}

struct WAnalogClock: View {
    let ctx: WidgetContext
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let m = WM(ctx)
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            WTile(ctx, padding: m.short * 0.08) {
                if m.isSmall {
                    WAnalogFace(date: tl.date)
                } else {
                    m.axis(spacing: m.pad) {
                        WAnalogFace(date: tl.date).frame(width: m.short * 0.84, height: m.short * 0.84)
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                            Text(WTime.formatter("EEE").string(from: tl.date).uppercased())
                                .font(m.font(0.15, .bold)).foregroundStyle(.red)
                            Text(WTime.formatter("d").string(from: tl.date))
                                .font(m.font(0.36, .semibold)).monospacedDigit()
                            Text(WTime.short(tl.date, use24: prefs.value.use24Hour))
                                .font(m.font(0.13, .medium)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

// MARK: - Rings

struct WRingClock: View {
    let ctx: WidgetContext
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let m = WM(ctx)
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let c = WTime.components(tl.date)
            let hourProgress = prefs.value.use24Hour ? (Double(c.h) + Double(c.m) / 60) / 24 : (Double(c.h % 12) + Double(c.m) / 60) / 12
            WTile(ctx, padding: m.short * 0.08) {
                m.axis(spacing: m.pad) {
                    rings(c: c, hourProgress: hourProgress, d: m.short * 0.84)
                    if !m.isSmall {
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: 2) {
                            legend("H", String(format: "%02d", prefs.value.use24Hour ? c.h : (c.h % 12 == 0 ? 12 : c.h % 12)), .pink, m)
                            legend("M", String(format: "%02d", c.m), .green, m)
                            legend("S", String(format: "%02d", c.s), .cyan, m)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private func rings(c: (h: Int, m: Int, s: Int, frac: Double), hourProgress: Double, d: CGFloat) -> some View {
        let lw = d * 0.105
        return ZStack {
            WRing(progress: hourProgress, color: .pink, lineWidth: lw, track: .pink.opacity(0.18))
            WRing(progress: (Double(c.m) + Double(c.s) / 60) / 60, color: .green, lineWidth: lw, track: .green.opacity(0.18))
                .padding(lw * 1.25)
            WRing(progress: Double(c.s) / 60, color: .cyan, lineWidth: lw, track: .cyan.opacity(0.18))
                .padding(lw * 2.5)
        }
        .frame(width: d, height: d)
    }

    private func legend(_ k: String, _ v: String, _ color: Color, _ m: WM) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: m.short * 0.09, height: m.short * 0.09)
            Text(v).font(m.font(0.19, .semibold)).monospacedDigit()
        }
    }
}

// MARK: - Pixel

struct WPixelClock: View {
    let ctx: WidgetContext
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let m = WM(ctx)
        let p = prefs.value
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let c = WTime.components(tl.date)
            let hour = p.use24Hour ? c.h : (c.h % 12 == 0 ? 12 : c.h % 12)
            let hh = String(format: "%02d", hour), mm = String(format: "%02d", c.m), ss = String(format: "%02d", c.s)
            let blink = c.s % 2 == 0
            let lines: [String] = {
                if m.isSmall || !m.horizontal {
                    var l = [hh, mm]
                    if !m.horizontal && (m.isLarge || p.showSeconds) { l.append(ss) }
                    return l
                }
                return [m.isLarge || p.showSeconds ? "\(hh):\(mm):\(ss)" : "\(hh):\(mm)"]
            }()
            WTile(ctx, tint: nil, padding: m.short * 0.12) {
                WDotMatrix(lines: lines, colonOn: blink)
            }
        }
    }
}

/// Renders digits/colons as a 5×7 dot-matrix display using Canvas.
struct WDotMatrix: View {
    let lines: [String]
    var colonOn = true
    var color: Color = .orange

    private static let glyphs: [Character: [String]] = [
        "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
        "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        "2": ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        "3": ["11111", "00010", "00100", "00010", "00001", "10001", "01110"],
        "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
        "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
        ":": ["0", "0", "1", "0", "1", "0", "0"],
    ]

    var body: some View {
        Canvas { gc, size in
            let colsPerLine = lines.map(columns(for:))
            let maxCols = CGFloat(colsPerLine.max() ?? 1)
            let rows = CGFloat(lines.count * 7 + (lines.count - 1) * 2)
            let pitch = min(size.width / maxCols, size.height / rows)
            let dot = pitch * 0.78
            let totalH = rows * pitch
            var y0 = (size.height - totalH) / 2
            for (li, line) in lines.enumerated() {
                let lineW = CGFloat(colsPerLine[li]) * pitch
                var x0 = (size.width - lineW) / 2
                for ch in line {
                    guard let g = Self.glyphs[ch] else { continue }
                    let w = g[0].count
                    for (r, row) in g.enumerated() {
                        for (cIdx, bit) in row.enumerated() {
                            var on = bit == "1"
                            if ch == ":" && !colonOn { on = false }
                            let rect = CGRect(x: x0 + CGFloat(cIdx) * pitch + (pitch - dot) / 2,
                                              y: y0 + CGFloat(r) * pitch + (pitch - dot) / 2, width: dot, height: dot)
                            let path = Path(roundedRect: rect, cornerRadius: dot * 0.3)
                            gc.fill(path, with: .color(on ? color : Color.primary.opacity(0.08)))
                        }
                    }
                    x0 += CGFloat(w + 1) * pitch
                }
                y0 += 9 * pitch
            }
        }
        .shadow(color: color.opacity(0.5), radius: 2)
    }

    private func columns(for line: String) -> Int {
        let widths = line.compactMap { Self.glyphs[$0]?[0].count }
        return widths.reduce(0, +) + max(0, widths.count - 1)
    }
}

// MARK: - Day progress

struct WDayProgress: View {
    let ctx: WidgetContext

    var body: some View {
        let m = WM(ctx)
        TimelineView(.periodic(from: .now, by: 30)) { tl in
            let start = Calendar.current.startOfDay(for: tl.date)
            let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            let progress = tl.date.timeIntervalSince(start) / end.timeIntervalSince(start)
            WTile(ctx, padding: m.short * 0.1) {
                m.axis(spacing: m.pad) {
                    ZStack {
                        WRing(progress: progress, color: .indigo, lineWidth: m.short * 0.09)
                        VStack(spacing: 0) {
                            Text("\(Int(progress * 100))").font(m.font(0.26, .bold)).monospacedDigit()
                            Text("%").font(m.font(0.11, .bold)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: m.short * 0.8, height: m.short * 0.8)
                    if !m.isSmall {
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: 2) {
                            Text("of today").font(m.font(0.15, .medium)).foregroundStyle(.secondary)
                            Text(WidgetFormatShort.hoursMinutes(end.timeIntervalSince(tl.date)))
                                .font(m.font(0.22, .semibold)).monospacedDigit()
                            Text("left").font(m.font(0.15, .medium)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

enum WidgetFormatShort {
    static func hoursMinutes(_ seconds: TimeInterval) -> String {
        let t = max(0, Int(seconds) / 60)
        return t >= 60 ? "\(t / 60)h \(t % 60)m" : "\(t)m"
    }
}

// MARK: - Date tile

struct WDateTile: View {
    let ctx: WidgetContext

    var body: some View {
        let m = WM(ctx)
        TimelineView(.everyMinute) { tl in
            WTile(ctx, padding: 0) {
                m.axis(spacing: 0) {
                    VStack(spacing: 0) {
                        Text(WTime.formatter("EEE").string(from: tl.date).uppercased())
                            .font(m.font(0.16, .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: m.short * 0.27)
                            .background(Color.red.gradient)
                        Text(WTime.formatter("d").string(from: tl.date))
                            .font(.system(size: m.short * 0.5, weight: .regular, design: .default))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .minimumScaleFactor(0.5)
                    }
                    .frame(width: m.short, height: m.short)
                    if !m.isSmall {
                        let week = Calendar.current.component(.weekOfYear, from: tl.date)
                        let dayOfYear = Calendar.current.ordinality(of: .day, in: .year, for: tl.date) ?? 1
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                            Text(WTime.formatter("MMMM").string(from: tl.date)).font(m.font(0.19, .semibold))
                            Text(WTime.formatter("yyyy").string(from: tl.date)).font(m.font(0.15, .medium)).foregroundStyle(.secondary)
                            Text("Week \(week) · Day \(dayOfYear)").font(m.font(0.12, .medium)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .padding(m.pad)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }
}
