import AppKit
import EventKit
import SwiftUI

/// Value snapshot of an `EKEvent` (EventKit objects aren't safe to hold across threads).
struct WEventItem: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: Color
    let calendar: String
    let location: String?
    let notes: String?
    let url: URL?

    var joinLink: (service: WidgetMeetingLink.Service, url: URL)? {
        WidgetMeetingLink.detect(in: [url?.absoluteString, location, notes])
    }

    func isOngoing(at now: Date) -> Bool { start <= now && end > now }
}

struct WReminderItem: Identifiable, Equatable {
    let id: String
    let title: String
    let due: Date?
    let color: Color
    let list: String
    let priority: Int

    var isOverdue: Bool { due.map { $0 < Calendar.current.startOfDay(for: Date()) } ?? false }
}

/// Shared EventKit access for the calendar-ish widgets. Access is requested only when a widget
/// that needs it is first shown in the Dock (never from previews).
@MainActor
final class WEventKit: ObservableObject {
    static let shared = WEventKit()

    let store = EKEventStore()
    @Published private(set) var eventStatus = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var reminderStatus = EKEventStore.authorizationStatus(for: .reminder)
    @Published private(set) var generation = 0
    @Published private(set) var reminders: [WReminderItem] = []
    @Published private(set) var remindersLoaded = false

    private var eventCache: (key: String, items: [WEventItem])?
    private var observer: NSObjectProtocol?
    private var requestingEvents = false
    private var requestingReminders = false

    /// Store-change observation runs only while a calendar/reminders widget has asked for data
    /// since Hatch started; `shutdown()` (Hatch switched off) ends it and drops what was read.
    private(set) var isActive = false
    /// Which data a widget has asked for this activation (reminders aren't read for a calendar).
    private var wantsReminders = false
    /// Bumped by `shutdown()`; completions from an earlier activation are ignored.
    private var activation = 0

    private init() {}

    private func activate() {
        guard !isActive else { return }
        isActive = true
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.storeChanged() }
        }
    }

    func shutdown() {
        isActive = false
        wantsReminders = false
        activation += 1
        requestingEvents = false
        requestingReminders = false
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        eventCache = nil
        reminders = []
        remindersLoaded = false
    }

    var eventsGranted: Bool { eventStatus.rawValue == 3 }
    var remindersGranted: Bool { reminderStatus.rawValue == 3 }

    private func storeChanged() {
        guard isActive else { return }
        eventCache = nil
        generation += 1
        if wantsReminders, remindersGranted { reloadReminders() }
    }

    private func refreshStatus() {
        eventStatus = EKEventStore.authorizationStatus(for: .event)
        reminderStatus = EKEventStore.authorizationStatus(for: .reminder)
    }

    // MARK: Access

    /// Called when a calendar widget appears: prompts once if never asked.
    func ensureEvents() {
        activate()
        refreshStatus()
        guard eventStatus == .notDetermined, !requestingEvents else { return }
        requestingEvents = true
        let current = activation
        store.compatRequestAccess(to: .event) { _, _ in
            Task { @MainActor in
                let me = WEventKit.shared
                guard me.activation == current else { return }
                me.requestingEvents = false
                me.store.reset()
                me.refreshStatus()
                me.storeChanged()
            }
        }
    }

    func ensureReminders() {
        activate()
        wantsReminders = true
        refreshStatus()
        if remindersGranted, !remindersLoaded { reloadReminders() }
        guard reminderStatus == .notDetermined, !requestingReminders else { return }
        requestingReminders = true
        let current = activation
        store.compatRequestAccess(to: .reminder) { _, _ in
            Task { @MainActor in
                let me = WEventKit.shared
                guard me.activation == current else { return }
                me.requestingReminders = false
                me.refreshStatus()
                me.storeChanged()
            }
        }
    }

    /// Re-prompt if possible, otherwise open System Settings › Privacy.
    func grantEvents() {
        refreshStatus()
        if eventStatus == .notDetermined { ensureEvents() } else { WSystem.openPrivacyPane("Privacy_Calendars") }
    }

    func grantReminders() {
        refreshStatus()
        if reminderStatus == .notDetermined { ensureReminders() } else { WSystem.openPrivacyPane("Privacy_Reminders") }
    }

    // MARK: Events

    /// Events overlapping [from, to), sorted by start. Cached per store generation and minute.
    func events(from: Date, to: Date) -> [WEventItem] {
        guard eventsGranted else { return [] }
        let key = "\(generation)|\(Int(from.timeIntervalSince1970 / 60))|\(Int(to.timeIntervalSince1970 / 60))"
        if let c = eventCache, c.key == key { return c.items }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        let items = store.events(matching: predicate)
            .filter { $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .map(Self.item)
        eventCache = (key, items)
        return items
    }

    func upcoming(days: Int = 7, now: Date = Date()) -> [WEventItem] {
        let start = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: days, to: start) ?? now.addingTimeInterval(Double(days) * 86_400)
        return events(from: start, to: end).filter { $0.end > now }
    }

    /// Days in a month that have at least one event (day-of-month numbers).
    func busyDays(inMonthOf date: Date) -> Set<Int> {
        guard eventsGranted, let interval = Calendar.current.dateInterval(of: .month, for: date) else { return [] }
        var days = Set<Int>()
        for e in events(from: interval.start, to: interval.end) {
            var d = max(e.start, interval.start)
            while d < min(e.end, interval.end) {
                days.insert(Calendar.current.component(.day, from: d))
                guard let next = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: d)) else { break }
                d = next
            }
            if e.start == e.end { days.insert(Calendar.current.component(.day, from: e.start)) }
        }
        return days
    }

    private static func item(_ e: EKEvent) -> WEventItem {
        WEventItem(id: (e.eventIdentifier ?? UUID().uuidString) + "\(e.startDate.timeIntervalSince1970)",
                   title: (e.title?.isEmpty == false ? e.title! : "Untitled"),
                   start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                   color: Color(nsColor: e.calendar?.color ?? .systemBlue),
                   calendar: e.calendar?.title ?? "",
                   location: e.location, notes: e.notes, url: e.url)
    }

    // MARK: Reminders

    func reloadReminders() {
        guard isActive, remindersGranted else { return }
        let current = activation
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        store.fetchReminders(matching: predicate) { result in
            let items: [WReminderItem] = (result ?? []).map { r in
                WReminderItem(id: r.calendarItemIdentifier, title: r.title ?? "",
                              due: r.dueDateComponents.flatMap { Calendar.current.date(from: $0) },
                              color: Color(nsColor: r.calendar?.color ?? .systemOrange),
                              list: r.calendar?.title ?? "", priority: r.priority)
            }
            .sorted { a, b in
                switch (a.due, b.due) {
                case let (x?, y?): return x < y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
                }
            }
            Task { @MainActor in
                guard WEventKit.shared.activation == current else { return }  // Hatch switched off meanwhile
                WEventKit.shared.reminders = items
                WEventKit.shared.remindersLoaded = true
            }
        }
    }

    func complete(_ item: WReminderItem) {
        guard let r = store.calendarItem(withIdentifier: item.id) as? EKReminder else { return }
        r.isCompleted = true
        try? store.save(r, commit: true)
        withAnimation { reminders.removeAll { $0.id == item.id } }
    }

    func addReminder(_ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let cal = store.defaultCalendarForNewReminders() else { return }
        let r = EKReminder(eventStore: store)
        r.title = t
        r.calendar = cal
        try? store.save(r, commit: true)
        reloadReminders()
    }

    // MARK: Samples for previews

    static func sampleEvents(now: Date = Date()) -> [WEventItem] {
        let cal = Calendar.current
        func at(_ dayOffset: Int, _ h: Int, _ m: Int) -> Date {
            let d = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: now)) ?? now
            return cal.date(bySettingHour: h, minute: m, second: 0, of: d) ?? now
        }
        let soon = now.addingTimeInterval(14 * 60)
        return [
            WEventItem(id: "s1", title: "Design review", start: soon, end: soon.addingTimeInterval(45 * 60), allDay: false,
                       color: .blue, calendar: "Work", location: "https://meet.google.com/abc-defg-hij", notes: nil, url: nil),
            WEventItem(id: "s2", title: "Lunch with Sam", start: soon.addingTimeInterval(2 * 3600), end: soon.addingTimeInterval(3 * 3600),
                       allDay: false, color: .green, calendar: "Personal", location: "Café Lisboa", notes: nil, url: nil),
            WEventItem(id: "s3", title: "Team standup", start: at(1, 9, 30), end: at(1, 9, 45), allDay: false,
                       color: .blue, calendar: "Work", location: nil, notes: nil, url: nil),
            WEventItem(id: "s4", title: "Gym", start: at(1, 18, 0), end: at(1, 19, 0), allDay: false,
                       color: .orange, calendar: "Personal", location: nil, notes: nil, url: nil),
        ]
    }

    static let sampleReminders: [WReminderItem] = [
        WReminderItem(id: "r1", title: "Pick up groceries", due: Date(), color: .orange, list: "Home", priority: 0),
        WReminderItem(id: "r2", title: "Send invoice", due: Date().addingTimeInterval(86_400), color: .blue, list: "Work", priority: 1),
        WReminderItem(id: "r3", title: "Call the dentist", due: nil, color: .purple, list: "Personal", priority: 0),
        WReminderItem(id: "r4", title: "Water plants", due: nil, color: .green, list: "Home", priority: 0),
    ]
}

/// Formats event times relative to today: "10:30", "Tomorrow 9:00", "Mon 14:00", "All day".
enum WEventFormat {
    @MainActor
    static func when(_ e: WEventItem, now: Date = Date()) -> String {
        let use24 = WidgetPrefs.current.use24Hour
        let cal = Calendar.current
        if e.allDay { return cal.isDateInToday(e.start) || e.isOngoing(at: now) ? "All day" : dayName(e.start) }
        let t = WTime.short(e.start, use24: use24)
        if cal.isDateInToday(e.start) { return t }
        if cal.isDateInTomorrow(e.start) { return "Tomorrow \(t)" }
        return "\(dayName(e.start)) \(t)"
    }

    @MainActor
    static func range(_ e: WEventItem) -> String {
        if e.allDay { return "All day" }
        let use24 = WidgetPrefs.current.use24Hour
        return "\(WTime.short(e.start, use24: use24)) – \(WTime.short(e.end, use24: use24))"
    }

    static func dayName(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInTomorrow(d) { return "Tomorrow" }
        return WTime.formatter("EEE").string(from: d)
    }

    /// "in 12m", "in 2h 5m", "Now", "Tomorrow".
    static func countdown(_ e: WEventItem, now: Date) -> String {
        if e.isOngoing(at: now) { return "Now" }
        let s = e.start.timeIntervalSince(now)
        if s < 60 { return "Starting" }
        if s < 86_400 { return "in " + WidgetFormat.compactDuration(s - s.truncatingRemainder(dividingBy: 60) + 59) }
        return dayName(e.start)
    }
}

/// Shown in place of a calendar/reminders widget until access is granted.
struct WAccessTile: View {
    let m: WM
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            WTileMessage(m: m, symbol: symbol, text: "Grant access", color: .orange)
        }
        .buttonStyle(WPressStyle())
    }
}
