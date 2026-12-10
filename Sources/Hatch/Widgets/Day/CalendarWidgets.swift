import AppKit
import SwiftUI

@MainActor
enum WDayWidgets {
    static func register() {
        wRegister("day.calendar", "Mini Calendar", WCat.day, symbol: "calendar",
                  summary: "This month at a glance; click for a navigable month with your events.",
                  sizes: [.small, .wide, .large],
                  view: { WMiniCalendarTile(ctx: $0) }, expanded: { _ in WMonthExpanded() })
        wRegister("day.agenda", "Agenda", WCat.day, symbol: "list.bullet.rectangle.fill",
                  summary: "Your upcoming events from Calendar.", sizes: [.small, .wide, .large], defaultSize: .wide,
                  permission: "Calendars",
                  view: { WAgendaTile(ctx: $0) }, expanded: { _ in WAgendaExpanded() })
        wRegister("day.nextmeeting", "Next Meeting", WCat.day, symbol: "video.fill",
                  summary: "Countdown to your next meeting with a one-click Join button for Zoom, Meet and Teams links.",
                  sizes: [.small, .wide, .large], defaultSize: .wide, permission: "Calendars",
                  view: { WNextMeetingTile(ctx: $0) }, expanded: { _ in WNextMeetingExpanded() })
        wRegister("day.reminders", "Reminders", WCat.day, symbol: "checklist",
                  summary: "Your open reminders; check them off right from the Dock.",
                  sizes: [.small, .wide, .large], defaultSize: .wide, permission: "Reminders",
                  view: { WRemindersTile(ctx: $0) }, expanded: { _ in WRemindersExpanded() })
        wRegister("day.todo", "To-Do", WCat.day, symbol: "checkmark.circle.fill",
                  summary: "A simple local to-do list stored on this Mac.",
                  sizes: [.small, .wide, .large], defaultSize: .wide,
                  view: { WTodoTile(ctx: $0) }, expanded: { _ in WTodoExpanded() })
        wRegister("day.notes", "Quick Notes", WCat.day, symbol: "note.text",
                  summary: "A sticky note for each placed widget. Click to edit.",
                  sizes: [.small, .wide, .large], defaultSize: .wide,
                  view: { WNoteTile(ctx: $0) }, expanded: { WNoteExpanded(ctx: $0) })
    }
}

// MARK: - Month grid

struct WMonthGrid: View {
    let month: Date
    var today = Date()
    var selected: Date? = nil
    var busy: Set<Int> = []
    var numbers = true
    var cell: CGFloat
    var showHeader = true
    var onSelect: ((Date) -> Void)? = nil

    var body: some View {
        let cal = Calendar.current
        let days = Self.cells(for: month)
        VStack(spacing: cell * 0.08) {
            if showHeader {
                HStack(spacing: 0) {
                    ForEach(Self.weekdaySymbols(), id: \.self) { s in
                        Text(s).font(.system(size: cell * 0.42, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: cell)
                    }
                }
            }
            ForEach(0..<(days.count / 7), id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { col in
                        let d = days[row * 7 + col]
                        dayCell(d, cal: cal)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func dayCell(_ d: Date?, cal: Calendar) -> some View {
        if let d {
            let isToday = cal.isDate(d, inSameDayAs: today)
            let isSel = selected.map { cal.isDate(d, inSameDayAs: $0) } ?? false
            let n = cal.component(.day, from: d)
            let weekend = cal.isDateInWeekend(d)
            let content = ZStack {
                if isToday {
                    Circle().fill(Color.red)
                } else if isSel {
                    Circle().fill(Color.primary.opacity(0.14))
                }
                if numbers {
                    Text("\(n)")
                        .font(.system(size: cell * 0.46, weight: isToday ? .bold : .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isToday ? Color.white : (weekend ? Color.secondary : Color.primary))
                } else if !isToday {
                    Circle().fill(Color.primary.opacity(d < today ? 0.18 : 0.45)).frame(width: cell * 0.4, height: cell * 0.4)
                }
                if busy.contains(n) {
                    Circle().fill(isToday ? Color.white : Color.accentColor)
                        .frame(width: cell * 0.13, height: cell * 0.13)
                        .offset(y: cell * 0.34)
                }
            }
            .frame(width: cell, height: cell)
            if let onSelect {
                Button { onSelect(d) } label: { content }.buttonStyle(WPressStyle())
            } else {
                content
            }
        } else {
            Color.clear.frame(width: cell, height: cell)
        }
    }

    static func weekdaySymbols() -> [String] {
        let cal = Calendar.current
        let syms = cal.veryShortStandaloneWeekdaySymbols
        let first = cal.firstWeekday - 1
        return (0..<7).map { syms[(first + $0) % 7] }
    }

    /// Dates for the month laid out in whole weeks (nil = padding).
    static func cells(for month: Date) -> [Date?] {
        let cal = Calendar.current
        guard let interval = cal.dateInterval(of: .month, for: month),
              let count = cal.range(of: .day, in: .month, for: month)?.count else { return [] }
        let weekday = cal.component(.weekday, from: interval.start)
        let lead = (weekday - cal.firstWeekday + 7) % 7
        var out: [Date?] = Array(repeating: nil, count: lead)
        for i in 0..<count { out.append(cal.date(byAdding: .day, value: i, to: interval.start)) }
        while out.count % 7 != 0 { out.append(nil) }
        return out
    }

    /// The 7 days of the week containing `date`.
    static func week(of date: Date, offset: Int = 0) -> [Date] {
        let cal = Calendar.current
        let start = cal.dateInterval(of: .weekOfYear, for: date)?.start ?? cal.startOfDay(for: date)
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0 + offset * 7, to: start) }
    }
}

struct WMiniCalendarTile: View {
    let ctx: WidgetContext
    @ObservedObject private var ek = WEventKit.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        TimelineView(.everyMinute) { tl in
            let now = tl.date
            let busy = preview ? [] : ek.busyDays(inMonthOf: now)
            WTile(ctx, padding: m.short * 0.08) {
                if m.isSmall {
                    VStack(spacing: m.short * 0.03) {
                        Text(WTime.formatter("MMM").string(from: now).uppercased())
                            .font(m.font(0.13, .bold)).foregroundStyle(.red)
                        let rows = CGFloat(WMonthGrid.cells(for: now).count / 7)
                        let header = m.short >= 80
                        WMonthGrid(month: now, today: now, busy: busy, numbers: header,
                                   cell: min((m.w - m.short * 0.16) / 7,
                                             (m.h - m.short * 0.4) / ((rows + (header ? 1 : 0)) * 1.08)),
                                   showHeader: header)
                    }
                } else if m.horizontal && !m.isLarge {
                    HStack(spacing: m.pad * 0.6) {
                        dateBlock(now, m: m)
                        let rows = CGFloat(WMonthGrid.cells(for: now).count / 7)
                        WMonthGrid(month: now, today: now, busy: busy, numbers: false,
                                   cell: min((m.w - m.short * 0.95) / 7, (m.h - m.short * 0.18) / (rows * 1.08)), showHeader: false)
                            .frame(maxWidth: .infinity)
                    }
                } else if m.horizontal {
                    HStack(spacing: m.pad) {
                        dateBlock(now, m: m)
                        VStack(spacing: m.short * 0.04) {
                            weekRow(now, m: m, header: true, offset: 0, busy: busy)
                            weekRow(now, m: m, header: false, offset: 1, busy: busy)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: m.pad) {
                        dateBlock(now, m: m)
                        let rows = CGFloat(WMonthGrid.cells(for: now).count / 7)
                        let cell = min((m.w - m.short * 0.16) / 7, (m.h - m.short) / (rows + 1.5))
                        WMonthGrid(month: now, today: now, busy: busy, numbers: m.isLarge, cell: cell, showHeader: m.isLarge)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func dateBlock(_ now: Date, m: WM) -> some View {
        VStack(spacing: 0) {
            Text(WTime.formatter("EEE").string(from: now).uppercased()).font(m.font(0.14, .bold)).foregroundStyle(.red)
            Text(WTime.formatter("d").string(from: now)).font(m.font(0.42, .medium)).monospacedDigit()
            Text(WTime.formatter("MMM").string(from: now)).font(m.font(0.12, .semibold)).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .frame(width: m.short * 0.7)
    }

    private func weekRow(_ now: Date, m: WM, header: Bool, offset: Int, busy: Set<Int>) -> some View {
        let days = WMonthGrid.week(of: now, offset: offset)
        let symbols = WMonthGrid.weekdaySymbols()
        let cell = min((m.long - m.short * 0.95) / 7.4, m.short * (m.isLarge ? 0.36 : 0.42))
        let cal = Calendar.current
        return VStack(spacing: 1) {
            if header {
                HStack(spacing: cell * 0.06) {
                    ForEach(0..<7, id: \.self) { i in
                        Text(symbols[i]).font(.system(size: cell * 0.36, weight: .semibold)).foregroundStyle(.secondary).frame(width: cell)
                    }
                }
            }
            HStack(spacing: cell * 0.06) {
                ForEach(days, id: \.self) { d in
                    let today = cal.isDate(d, inSameDayAs: now)
                    ZStack {
                        if today { Circle().fill(Color.red) }
                        Text("\(cal.component(.day, from: d))")
                            .font(.system(size: cell * 0.46, weight: today ? .bold : .medium, design: .rounded))
                            .foregroundStyle(today ? Color.white : (d < cal.startOfDay(for: now) ? Color.secondary : Color.primary))
                        if busy.contains(cal.component(.day, from: d)), cal.isDate(d, equalTo: now, toGranularity: .month) {
                            Circle().fill(today ? Color.white : Color.accentColor).frame(width: cell * 0.12, height: cell * 0.12)
                                .offset(y: cell * 0.36)
                        }
                    }
                    .frame(width: cell, height: cell)
                }
            }
        }
    }
}

struct WMonthExpanded: View {
    @ObservedObject private var ek = WEventKit.shared
    @State private var month = Date()
    @State private var selected = Date()
    @Environment(\.wPreview) private var preview

    var body: some View {
        let cal = Calendar.current
        WPopover(WTime.formatter("MMMM yyyy").string(from: month), symbol: "calendar", color: .red, accessory: {
            HStack(spacing: 4) {
                WCircleButton(symbol: "chevron.left", size: 24) { shift(-1) }
                Button("Today") { month = Date(); selected = Date() }
                    .buttonStyle(WPressStyle()).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 4)
                WCircleButton(symbol: "chevron.right", size: 24) { shift(1) }
            }
        }) {
            VStack(alignment: .leading, spacing: 10) {
                WMonthGrid(month: month, today: Date(), selected: selected, busy: preview ? [] : ek.busyDays(inMonthOf: month),
                           numbers: true, cell: 33) { selected = $0 }
                    .frame(maxWidth: .infinity)
                Divider()
                if ek.eventsGranted || preview {
                    let start = cal.startOfDay(for: selected)
                    let events = preview ? WEventKit.sampleEvents(now: start)
                        : ek.events(from: start, to: cal.date(byAdding: .day, value: 1, to: start) ?? start)
                    Text(WTime.template("EEEEMMMMd").string(from: selected)).font(.system(size: 12, weight: .semibold))
                    if events.isEmpty {
                        Text("No events").font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(spacing: 4) { ForEach(events) { WEventRow(event: $0, compact: true) } }
                        }
                        .scrollIndicators(.never)
                    }
                } else if !preview {
                    HStack {
                        Text("Show your events on the calendar").font(.system(size: 12)).foregroundStyle(.secondary)
                        Spacer()
                        WPillButton(title: "Allow", symbol: "lock.open") { ek.grantEvents() }
                    }
                }
            }
        }
    }

    private func shift(_ n: Int) {
        month = Calendar.current.date(byAdding: .month, value: n, to: month) ?? month
    }
}

// MARK: - Event row

struct WEventRow: View {
    let event: WEventItem
    var compact = false
    @Environment(\.wPreview) private var preview

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(event.color).frame(width: 4)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(WEventFormat.range(event))
                    if let loc = event.location, !loc.isEmpty, event.joinLink == nil {
                        Text("· \(loc)").lineLimit(1)
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let link = event.joinLink {
                WPillButton(title: "Join", symbol: "video.fill", tint: .green, prominent: true) {
                    NSWorkspace.shared.open(link.url)
                }
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(WRowCard(radius: 8))
    }
}

// MARK: - Agenda

struct WAgendaTile: View {
    let ctx: WidgetContext
    @ObservedObject private var ek = WEventKit.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        TimelineView(.everyMinute) { tl in
            let events = preview ? WEventKit.sampleEvents(now: tl.date) : ek.upcoming(now: tl.date)
            WTile(ctx, padding: m.short * 0.09) {
                if !preview && !ek.eventsGranted {
                    WAccessTile(m: m, symbol: "calendar.badge.exclamationmark") { ek.grantEvents() }
                } else if m.isSmall {
                    let today = events.filter { Calendar.current.isDateInToday($0.start) || $0.isOngoing(at: tl.date) }
                    VStack(spacing: 0) {
                        Text(today.isEmpty ? "FREE" : "TODAY").font(m.font(0.13, .bold)).foregroundStyle(.red)
                        if today.isEmpty {
                            Image(systemName: "checkmark.circle.fill").font(m.font(0.38)).foregroundStyle(.green)
                                .padding(.top, m.short * 0.04)
                        } else {
                            Text("\(today.count)").font(m.font(0.42, .semibold)).monospacedDigit()
                            Text(today.count == 1 ? "event" : "events").font(m.font(0.12, .medium)).foregroundStyle(.secondary)
                        }
                    }
                } else if events.isEmpty {
                    WTileMessage(m: m, symbol: "calendar", text: "Nothing coming up")
                } else {
                    let perColumn = m.horizontal ? 2 : max(1, Int((m.h - m.pad) / (m.short * 0.5)))
                    let columns = m.horizontal ? (m.isLarge ? 2 : 1) : 1
                    let shown = Array(events.prefix(perColumn * columns))
                    HStack(alignment: .top, spacing: m.pad) {
                        ForEach(0..<columns, id: \.self) { c in
                            VStack(alignment: .leading, spacing: m.short * 0.06) {
                                ForEach(Array(shown.dropFirst(c * perColumn).prefix(perColumn))) { e in
                                    compactRow(e, m: m, now: tl.date)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .onAppear { if !preview { ek.ensureEvents() } }
        }
    }

    private func compactRow(_ e: WEventItem, m: WM, now: Date) -> some View {
        HStack(spacing: m.short * 0.06) {
            Capsule().fill(e.color).frame(width: max(2, m.short * 0.05))
            VStack(alignment: .leading, spacing: 0) {
                Text(e.title).font(m.font(m.horizontal ? 0.16 : 0.14, .semibold)).lineLimit(1)
                Text(e.isOngoing(at: now) && !e.allDay ? "Now" : WEventFormat.when(e, now: now))
                    .font(m.font(m.horizontal ? 0.13 : 0.12, .medium)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(height: m.short * 0.38)
    }
}

struct WAgendaExpanded: View {
    @ObservedObject private var ek = WEventKit.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        let events = preview ? WEventKit.sampleEvents() : ek.upcoming(days: 14)
        let groups = Dictionary(grouping: events) { Calendar.current.startOfDay(for: max($0.start, Calendar.current.startOfDay(for: Date()))) }
        WPopover("Agenda", symbol: "list.bullet.rectangle.fill", color: .red, subtitle: "Next 14 days", accessory: {
            WCircleButton(symbol: "calendar", size: 26, help: "Open Calendar") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
            }
        }) {
            if !preview && !ek.eventsGranted {
                WPopoverMessage(symbol: "calendar.badge.exclamationmark", title: "Calendar access needed",
                                message: "Hatch reads your events locally to show your agenda. Nothing leaves your Mac.",
                                buttonTitle: "Grant Access") { ek.grantEvents() }
            } else if events.isEmpty {
                WPopoverMessage(symbol: "sun.max", title: "Nothing scheduled", message: "Enjoy the free time.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(groups.keys.sorted(), id: \.self) { day in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(WEventFormat.dayName(day) + " · " + WTime.template("MMMd").string(from: day))
                                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                ForEach(groups[day] ?? []) { WEventRow(event: $0) }
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .onAppear { if !preview { ek.ensureEvents() } }
    }
}

// MARK: - Next meeting

@MainActor
enum WNextMeeting {
    static func next(now: Date, preview: Bool) -> WEventItem? {
        let events = preview ? WEventKit.sampleEvents(now: now) : WEventKit.shared.upcoming(days: 7, now: now)
        return events.first { !$0.allDay && $0.end > now }
    }
}

struct WNextMeetingTile: View {
    let ctx: WidgetContext
    @ObservedObject private var ek = WEventKit.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        TimelineView(.periodic(from: .now, by: 15)) { tl in
            let e = WNextMeeting.next(now: tl.date, preview: preview)
            let link = e?.joinLink
            let urgent = e.map { $0.start.timeIntervalSince(tl.date) < 5 * 60 } ?? false
            WTile(ctx, tint: urgent ? .green : nil, padding: m.short * 0.09) {
                if !preview && !ek.eventsGranted {
                    WAccessTile(m: m, symbol: "video.badge.ellipsis") { ek.grantEvents() }
                } else if let e {
                    if m.isSmall {
                        ZStack {
                            WRing(progress: countdownProgress(e, now: tl.date), color: e.color, lineWidth: m.short * 0.07)
                            VStack(spacing: 0) {
                                Image(systemName: link != nil ? "video.fill" : "calendar")
                                    .font(m.font(0.15)).foregroundStyle(e.color)
                                Text(shortCountdown(e, now: tl.date)).font(m.font(0.2, .bold)).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.5)
                            }
                            .padding(m.short * 0.1)
                        }
                    } else {
                        m.axis(spacing: m.pad) {
                            VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                                Text(WEventFormat.countdown(e, now: tl.date).uppercased())
                                    .font(m.font(0.13, .bold)).foregroundStyle(urgent ? Color.green : e.color)
                                Text(e.title).font(m.font(0.18, .semibold)).lineLimit(m.horizontal ? 1 : 3)
                                    .multilineTextAlignment(m.horizontal ? .leading : .center)
                                Text(m.isLarge ? WEventFormat.range(e) : WEventFormat.when(e, now: tl.date))
                                    .font(m.font(0.13, .medium)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                            if let link {
                                Button { NSWorkspace.shared.open(link.url) } label: {
                                    VStack(spacing: 1) {
                                        Image(systemName: "video.fill").font(m.font(0.2))
                                        if m.isLarge || !m.horizontal { Text("Join").font(m.font(0.12, .bold)) }
                                    }
                                    .foregroundStyle(.white)
                                    .frame(width: m.short * (m.isLarge ? 0.7 : 0.5), height: m.short * (m.isLarge ? 0.7 : 0.5))
                                    .background(RoundedRectangle(cornerRadius: m.short * 0.14, style: .continuous).fill(Color.green.gradient))
                                }
                                .buttonStyle(WPressStyle())
                                .help("Join \(link.service.rawValue)")
                            }
                        }
                    }
                } else {
                    WTileMessage(m: m, symbol: "checkmark.circle", text: "No meetings", color: .green)
                }
            }
            .onAppear { if !preview { ek.ensureEvents() } }
        }
    }

    private func countdownProgress(_ e: WEventItem, now: Date) -> Double {
        if e.isOngoing(at: now) { return now.timeIntervalSince(e.start) / max(60, e.end.timeIntervalSince(e.start)) }
        return 1 - min(1, e.start.timeIntervalSince(now) / 3600)
    }

    private func shortCountdown(_ e: WEventItem, now: Date) -> String {
        if e.isOngoing(at: now) { return "Now" }
        let s = e.start.timeIntervalSince(now)
        if s >= 86_400 { return WEventFormat.dayName(e.start) }
        return WidgetFormat.compactDuration(s + 59).components(separatedBy: " ").first ?? ""
    }
}

struct WNextMeetingExpanded: View {
    @ObservedObject private var ek = WEventKit.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { tl in
            let e = WNextMeeting.next(now: tl.date, preview: preview)
            WPopover("Next Meeting", symbol: "video.fill", color: .green) {
                if !preview && !ek.eventsGranted {
                    WPopoverMessage(symbol: "calendar.badge.exclamationmark", title: "Calendar access needed",
                                    message: "Hatch reads your events locally to find your next meeting.",
                                    buttonTitle: "Grant Access") { ek.grantEvents() }
                } else if let e {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(WEventFormat.countdown(e, now: tl.date)).font(.system(size: 12, weight: .bold)).foregroundStyle(e.color)
                        Text(e.title).font(.system(size: 20, weight: .semibold)).lineLimit(3)
                        Label(WEventFormat.when(e, now: tl.date) + " – " + WTime.short(e.end, use24: WidgetPrefs.current.use24Hour),
                              systemImage: "clock")
                        if !e.calendar.isEmpty {
                            Label(e.calendar, systemImage: "circle.fill").foregroundStyle(e.color)
                        }
                        if let loc = e.location, !loc.isEmpty {
                            Label(loc, systemImage: "mappin.and.ellipse").lineLimit(2)
                        }
                        if let notes = e.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                            Text(notes).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(4)
                                .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(WRowCard(radius: 8))
                        }
                        Spacer(minLength: 0)
                        if let link = e.joinLink {
                            Button { NSWorkspace.shared.open(link.url) } label: {
                                Label("Join \(link.service.rawValue)", systemImage: "video.fill")
                                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.green.gradient))
                            }
                            .buttonStyle(WPressStyle())
                        } else {
                            Text("No video link found in this event.").font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                    .font(.system(size: 12.5))
                } else {
                    WPopoverMessage(symbol: "checkmark.circle", title: "No upcoming meetings", message: "Nothing in the next 7 days.")
                }
            }
        }
        .onAppear { if !preview { ek.ensureEvents() } }
    }
}

// MARK: - Reminders

struct WCheckCircle: View {
    var color: Color
    var checked = false
    var size: CGFloat

    var body: some View {
        ZStack {
            Circle().strokeBorder(color.opacity(0.8), lineWidth: max(1, size * 0.1))
            if checked {
                Circle().fill(color).padding(size * 0.18)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
    }
}

struct WRemindersTile: View {
    let ctx: WidgetContext
    @ObservedObject private var ek = WEventKit.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        let items = preview ? WEventKit.sampleReminders : ek.reminders
        WTile(ctx, padding: m.short * 0.09) {
            if !preview && !ek.remindersGranted {
                WAccessTile(m: m, symbol: "checklist") { ek.grantReminders() }
            } else if m.isSmall {
                VStack(spacing: 0) {
                    Image(systemName: "checklist").font(m.font(0.2)).foregroundStyle(.orange)
                    Text("\(items.count)").font(m.font(0.36, .semibold)).monospacedDigit()
                    Text(items.contains(where: \.isOverdue) ? "overdue" : "open")
                        .font(m.font(0.12, .medium)).foregroundStyle(items.contains(where: \.isOverdue) ? .red : .secondary)
                }
            } else if items.isEmpty {
                WTileMessage(m: m, symbol: "checkmark.circle", text: "All done", color: .green)
            } else {
                let perColumn = m.horizontal ? 2 : max(1, Int((m.h - m.pad) / (m.short * 0.44)))
                let columns = m.horizontal && m.isLarge ? 2 : 1
                let shown = Array(items.prefix(perColumn * columns))
                HStack(alignment: .top, spacing: m.pad) {
                    ForEach(0..<columns, id: \.self) { c in
                        VStack(alignment: .leading, spacing: m.short * 0.07) {
                            ForEach(Array(shown.dropFirst(c * perColumn).prefix(perColumn))) { r in
                                HStack(spacing: m.short * 0.07) {
                                    Button { if !preview { ek.complete(r) } } label: {
                                        WCheckCircle(color: r.color, size: m.short * 0.22)
                                    }
                                    .buttonStyle(WPressStyle())
                                    Text(r.title).font(m.font(0.15, .medium)).lineLimit(m.horizontal ? 1 : 2)
                                        .foregroundStyle(r.isOverdue ? Color.red : Color.primary)
                                }
                                .frame(height: m.short * 0.34, alignment: .leading)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .onAppear { if !preview { ek.ensureReminders() } }
    }
}

struct WRemindersExpanded: View {
    @ObservedObject private var ek = WEventKit.shared
    @Environment(\.wPreview) private var preview
    @State private var draft = ""

    var body: some View {
        let items = preview ? WEventKit.sampleReminders : ek.reminders
        WPopover("Reminders", symbol: "checklist", color: .orange, subtitle: "\(items.count) open", accessory: {
            WCircleButton(symbol: "arrow.up.forward.app", size: 26, help: "Open Reminders") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app"))
            }
        }) {
            if !preview && !ek.remindersGranted {
                WPopoverMessage(symbol: "checklist", title: "Reminders access needed",
                                message: "Hatch reads and completes your reminders locally.",
                                buttonTitle: "Grant Access") { ek.grantReminders() }
            } else {
                VStack(spacing: 8) {
                    HStack {
                        TextField("New reminder", text: $draft).textFieldStyle(.roundedBorder)
                            .onSubmit { ek.addReminder(draft); draft = "" }
                        WCircleButton(symbol: "plus", size: 24, tint: .orange, filled: true) { ek.addReminder(draft); draft = "" }
                            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .background(WKeyFocusEnabler())
                    if items.isEmpty {
                        WPopoverMessage(symbol: "checkmark.circle", title: "All done!")
                    } else {
                        ScrollView {
                            VStack(spacing: 4) {
                                ForEach(items) { r in
                                    HStack(spacing: 9) {
                                        Button { if !preview { ek.complete(r) } } label: { WCheckCircle(color: r.color, size: 18) }
                                            .buttonStyle(WPressStyle())
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(r.title).font(.system(size: 12.5)).lineLimit(2)
                                            HStack(spacing: 4) {
                                                if let due = r.due {
                                                    Text(WEventFormat.dayName(due)).foregroundStyle(r.isOverdue ? .red : .secondary)
                                                }
                                                Text(r.list).foregroundStyle(r.color)
                                            }
                                            .font(.system(size: 10.5))
                                        }
                                        Spacer()
                                        if r.priority > 0 && r.priority < 5 {
                                            Image(systemName: "exclamationmark").foregroundStyle(.orange).font(.system(size: 11, weight: .bold))
                                        }
                                    }
                                    .padding(.vertical, 6).padding(.horizontal, 8)
                                    .background(WRowCard(radius: 8))
                                }
                            }
                        }
                        .scrollIndicators(.never)
                    }
                }
            }
        }
        .onAppear { if !preview { ek.ensureReminders(); ek.reloadReminders() } }
    }
}
