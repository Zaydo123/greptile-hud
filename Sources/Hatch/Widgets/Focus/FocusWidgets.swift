import AppKit
import Combine
import SwiftUI
import UserNotifications

@MainActor
enum WFocusWidgets {
    static func register() {
        wRegister("focus.pomodoro", "Pomodoro", WCat.focus, symbol: "timer",
                  summary: "Focus and break cycles with a chime and notification at each switch.",
                  sizes: [.small, .wide, .large], view: { WPomodoroTile(ctx: $0) }, expanded: { _ in WPomodoroExpanded() })
        wRegister("focus.timer", "Timer", WCat.focus, symbol: "hourglass",
                  summary: "A countdown timer with quick presets.",
                  sizes: [.small, .wide, .large], view: { WTimerTile(ctx: $0) }, expanded: { _ in WTimerExpanded() })
        wRegister("focus.habits", "Habit Tracker", WCat.focus, symbol: "flame.fill",
                  summary: "Daily check-ins with streaks. Click a habit to mark today done.",
                  sizes: [.small, .wide, .large], defaultSize: .wide,
                  view: { WHabitsTile(ctx: $0) }, expanded: { _ in WHabitsExpanded() })
    }
}

// MARK: - Notifications

@MainActor
enum WNotify {
    static func post(title: String, body: String, sound: Bool) {
        if sound { (NSSound(named: "Glass") ?? NSSound(named: "Ping"))?.play() }
        // UNUserNotificationCenter crashes outside a real .app bundle (e.g. `swift run`).
        guard WSystem.isBundled else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "hatch.widget.\(UUID().uuidString)", content: content, trigger: nil))
        }
    }
}

/// Pulsing colour overlay used for in-widget "time's up" feedback.
struct WFlashOverlay: View {
    let until: Date?
    let color: Color
    var radius: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.05, paused: !(until.map { $0 > Date() } ?? false))) { tl in
            if let until, until > tl.date {
                let phase = (sin(tl.date.timeIntervalSinceReferenceDate * 8) + 1) / 2
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(color.opacity(0.15 + 0.3 * phase))
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Pomodoro

@MainActor
final class WPomodoroModel: ObservableObject {
    static let shared = WPomodoroModel()

    struct Saved: Codable, Equatable {
        var state = WidgetPomodoro()
        var day = ""
    }

    let store = PersistedStore(name: "widgets-pomodoro", default: Saved())
    @Published private(set) var flashUntil: Date?
    private var timer: AnyCancellable?
    private var forward: AnyCancellable?

    private init() {
        forward = store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        rollover()
        ensureTimer()
    }

    var state: WidgetPomodoro { store.value.state }
    var config: WidgetPomodoro.Config { WidgetPrefs.current.pomodoroConfig }

    func color(_ phase: WidgetPomodoro.Phase? = nil) -> Color {
        switch phase ?? state.phase {
        case .work: return Color(red: 0.95, green: 0.33, blue: 0.27)
        case .shortBreak: return .green
        case .longBreak: return .teal
        }
    }

    func symbol(_ phase: WidgetPomodoro.Phase? = nil) -> String {
        (phase ?? state.phase) == .work ? "brain.head.profile" : "cup.and.saucer.fill"
    }

    func toggle() { mutate { $0.toggle(at: Date(), config: config) } }
    func skip() { mutate { $0.skip(at: Date(), config: config) } }
    func reset() { mutate { $0.reset() } }

    private func mutate(_ f: (inout WidgetPomodoro) -> Void) {
        rollover()
        var s = store.value.state
        f(&s)
        store.value.state = s
        ensureTimer()
    }

    private func rollover() {
        let today = WidgetDays.key(Date())
        if store.value.day != today {
            store.value.day = today
            store.value.state.completedTotal = 0
        }
    }

    private func ensureTimer() {
        if state.isRunning {
            if timer == nil {
                timer = Timer.publish(every: 1, tolerance: 0.2, on: .main, in: .common).autoconnect()
                    .sink { [weak self] _ in self?.tick() }
            }
        } else {
            timer = nil
        }
    }

    private func tick() {
        var s = store.value.state
        guard let finished = s.tick(at: Date(), config: config) else { return }
        rollover()
        store.value.state = s
        ensureTimer()
        flashUntil = Date().addingTimeInterval(6)
        let next = s.phase
        let body = finished == .work
            ? "Nice work. \(next.title) — \(Int(config.length(of: next) / 60)) min."
            : "Break's over. Time to focus for \(Int(config.length(of: .work) / 60)) min."
        WNotify.post(title: finished == .work ? "Focus session complete" : "\(finished.title) finished",
                     body: body, sound: WidgetPrefs.current.pomodoroSound)
    }

    /// Re-arms the tick after Hatch is switched back on (a session kept running while off).
    func resume() {
        rollover()
        ensureTimer()
    }

    func stop() { timer = nil }
}

private struct WSessionDots: View {
    let done: Int
    let total: Int
    let color: Color
    let size: CGFloat
    var body: some View {
        HStack(spacing: size * 0.6) {
            ForEach(0..<max(1, total), id: \.self) { i in
                Circle().fill(i < done ? color : Color.primary.opacity(0.15)).frame(width: size, height: size)
            }
        }
    }
}

struct WPomodoroTile: View {
    let ctx: WidgetContext
    @ObservedObject private var model = WPomodoroModel.shared
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let m = WM(ctx)
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let s = model.state
            let cfg = prefs.value.pomodoroConfig
            let color = model.color()
            WTile(ctx, tint: s.isRunning ? color : nil, padding: m.short * 0.09) {
                m.axis(spacing: m.pad) {
                    ZStack {
                        WRing(progress: s.isIdle ? 0 : s.progress(at: tl.date, config: cfg), color: color, lineWidth: m.short * 0.075)
                        VStack(spacing: 0) {
                            Image(systemName: model.symbol()).font(.system(size: m.short * 0.13, weight: .semibold)).foregroundStyle(color)
                            Text(WidgetFormat.clock(s.remaining(at: tl.date, config: cfg)))
                                .font(m.font(0.19, .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                        }
                        .padding(m.short * 0.12)
                    }
                    .frame(width: m.short * 0.82, height: m.short * 0.82)
                    if !m.isSmall {
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: m.short * 0.06) {
                            Text(s.phase.title).font(m.font(0.16, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                            WSessionDots(done: s.completedInSet, total: cfg.cyclesBeforeLongBreak, color: color, size: m.short * 0.07)
                        }
                        .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                        HStack(spacing: m.short * 0.06) {
                            if m.isLarge { WCircleButton(symbol: "forward.end.fill", size: m.short * 0.36) { model.skip() } }
                            WCircleButton(symbol: s.isRunning ? "pause.fill" : "play.fill", size: m.short * 0.44, tint: color, filled: true) {
                                model.toggle()
                            }
                        }
                    }
                }
            }
            .overlay(WFlashOverlay(until: model.flashUntil, color: color, radius: m.radius))
        }
    }
}

struct WPomodoroExpanded: View {
    @ObservedObject private var model = WPomodoroModel.shared
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        let s = model.state
        let cfg = prefs.value.pomodoroConfig
        let color = model.color()
        WPopover("Pomodoro", symbol: "timer", color: color, subtitle: "\(s.completedTotal) focus sessions today") {
            VStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: 1)) { tl in
                    ZStack {
                        WRing(progress: s.isIdle ? 0 : s.progress(at: tl.date, config: cfg), color: color, lineWidth: 10)
                        VStack(spacing: 2) {
                            Label(s.phase.title, systemImage: model.symbol()).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
                            Text(WidgetFormat.clock(s.remaining(at: tl.date, config: cfg)))
                                .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                            WSessionDots(done: s.completedInSet, total: cfg.cyclesBeforeLongBreak, color: color, size: 6)
                        }
                    }
                    .frame(width: 128, height: 128)
                    .overlay(WFlashOverlay(until: model.flashUntil, color: color, radius: 64))
                }
                HStack(spacing: 22) {
                    WCircleButton(symbol: "arrow.counterclockwise", size: 36, help: "Reset") { model.reset() }
                    WCircleButton(symbol: s.isRunning ? "pause.fill" : "play.fill", size: 46, tint: color, filled: true) { model.toggle() }
                    WCircleButton(symbol: "forward.end.fill", size: 38, help: "Skip to \(s.nextPhase(config: cfg, countingCurrent: false).title)") {
                        model.skip()
                    }
                }
                VStack(spacing: 4) {
                    stepper("Focus", $prefs.value.pomodoroWork, 5...90, 5)
                    stepper("Short break", $prefs.value.pomodoroShortBreak, 1...30, 1)
                    stepper("Long break", $prefs.value.pomodoroLongBreak, 5...60, 5)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(WRowCard())
            }
        }
    }

    private func stepper(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double) -> some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            Text("\(Int(value.wrappedValue)) min").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
            Stepper("", value: value, in: range, step: step).labelsHidden().controlSize(.small)
        }
    }
}

// MARK: - Timer

@MainActor
final class WTimerModel: ObservableObject {
    static let shared = WTimerModel()

    @Published private(set) var duration: TimeInterval = 5 * 60
    @Published private(set) var endDate: Date?
    @Published private(set) var pausedRemaining: TimeInterval?
    @Published private(set) var flashUntil: Date?
    private var timer: AnyCancellable?

    var isRunning: Bool { endDate != nil }
    var isIdle: Bool { endDate == nil && pausedRemaining == nil }

    func remaining(at now: Date) -> TimeInterval {
        if let endDate { return max(0, endDate.timeIntervalSince(now)) }
        return pausedRemaining ?? duration
    }

    func progress(at now: Date) -> Double {
        isIdle ? 0 : 1 - remaining(at: now) / max(1, duration)
    }

    func start(minutes: Double) {
        duration = minutes * 60
        pausedRemaining = nil
        endDate = Date().addingTimeInterval(duration)
        flashUntil = nil
        ensureTimer()
    }

    func toggle() {
        if let endDate {
            pausedRemaining = max(0, endDate.timeIntervalSinceNow)
            self.endDate = nil
        } else {
            endDate = Date().addingTimeInterval(pausedRemaining ?? duration)
            pausedRemaining = nil
            flashUntil = nil
        }
        ensureTimer()
    }

    func add(minutes: Double) {
        if let endDate {
            self.endDate = endDate.addingTimeInterval(minutes * 60)
            duration += minutes * 60
        } else if let p = pausedRemaining {
            pausedRemaining = max(0, p + minutes * 60)
            duration = max(60, duration + minutes * 60)
        } else {
            duration = min(24 * 3600, max(60, duration + minutes * 60))
        }
    }

    func reset() {
        endDate = nil
        pausedRemaining = nil
        flashUntil = nil
        ensureTimer()
    }

    private func ensureTimer() {
        if isRunning {
            if timer == nil {
                timer = Timer.publish(every: 0.5, tolerance: 0.1, on: .main, in: .common).autoconnect()
                    .sink { [weak self] _ in self?.tick() }
            }
        } else {
            timer = nil
        }
    }

    private func tick() {
        guard let endDate, endDate <= Date() else { return }
        self.endDate = nil
        pausedRemaining = nil
        ensureTimer()
        flashUntil = Date().addingTimeInterval(8)
        WNotify.post(title: "Timer done", body: "Your \(WidgetFormat.compactDuration(duration)) timer has finished.", sound: true)
    }

    /// Re-arms the tick after Hatch is switched back on; a timer that ended meanwhile fires now.
    func resume() { ensureTimer() }

    func stop() { timer = nil }
}

struct WTimerTile: View {
    let ctx: WidgetContext
    @ObservedObject private var model = WTimerModel.shared

    var body: some View {
        let m = WM(ctx)
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            WTile(ctx, tint: model.isRunning ? .orange : nil, padding: m.short * 0.09) {
                m.axis(spacing: m.pad) {
                    ZStack {
                        WRing(progress: model.progress(at: tl.date), color: .orange, lineWidth: m.short * 0.075)
                        VStack(spacing: 0) {
                            Image(systemName: "hourglass").font(.system(size: m.short * 0.13, weight: .semibold)).foregroundStyle(.orange)
                            Text(WidgetFormat.clock(model.remaining(at: tl.date)))
                                .font(m.font(0.19, .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                        }
                        .padding(m.short * 0.12)
                    }
                    .frame(width: m.short * 0.82, height: m.short * 0.82)
                    if !m.isSmall {
                        if m.isLarge && m.horizontal {
                            HStack(spacing: m.short * 0.06) {
                                ForEach([1, 5, 10, 25], id: \.self) { mins in
                                    Button { model.start(minutes: Double(mins)) } label: {
                                        Text("\(mins)m").font(m.font(0.15, .semibold))
                                            .frame(width: m.short * 0.46, height: m.short * 0.34)
                                            .background(Capsule().fill(Color.orange.opacity(0.15)))
                                    }
                                    .buttonStyle(WPressStyle())
                                }
                            }
                            .frame(maxWidth: .infinity)
                        } else if m.horizontal {
                            Spacer(minLength: 0)
                        }
                        WCircleButton(symbol: model.isRunning ? "pause.fill" : "play.fill", size: m.short * 0.44, tint: .orange, filled: true) {
                            model.toggle()
                        }
                    }
                }
            }
            .overlay(WFlashOverlay(until: model.flashUntil, color: .orange, radius: m.radius))
        }
    }
}

struct WTimerExpanded: View {
    @ObservedObject private var model = WTimerModel.shared
    @ObservedObject private var prefs = WidgetPrefs.store

    var body: some View {
        WPopover("Timer", symbol: "hourglass", color: .orange) {
            VStack(spacing: 14) {
                TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                    ZStack {
                        WRing(progress: model.progress(at: tl.date), color: .orange, lineWidth: 9)
                        VStack(spacing: 0) {
                            Text(WidgetFormat.clock(model.remaining(at: tl.date)))
                                .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                            if let end = model.endDate {
                                Label(WTime.short(end, use24: prefs.value.use24Hour), systemImage: "bell.fill")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: 140, height: 140)
                    .overlay(WFlashOverlay(until: model.flashUntil, color: .orange, radius: 70))
                }
                HStack(spacing: 18) {
                    WCircleButton(symbol: "minus", size: 34, help: "−1 minute") { model.add(minutes: -1) }
                    WCircleButton(symbol: "arrow.counterclockwise", size: 34, help: "Reset") { model.reset() }
                    WCircleButton(symbol: model.isRunning ? "pause.fill" : "play.fill", size: 48, tint: .orange, filled: true) { model.toggle() }
                    WCircleButton(symbol: "plus", size: 34, help: "+1 minute") { model.add(minutes: 1) }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(prefs.value.timerPresets, id: \.self) { mins in
                        Button { model.start(minutes: Double(mins)) } label: {
                            Text(mins >= 60 && mins % 60 == 0 ? "\(mins / 60)h" : "\(mins)m")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(maxWidth: .infinity).padding(.vertical, 7)
                                .background(Capsule().fill(Color.orange.opacity(0.14)))
                        }
                        .buttonStyle(WPressStyle())
                    }
                }
            }
        }
    }
}

// MARK: - Habits

struct WHabit: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var symbol: String
    var colorIndex: Int
    var days: [String] = []

    var daySet: Set<String> { Set(days) }
    var color: Color { WHabit.palette[colorIndex % WHabit.palette.count] }
    static let palette: [Color] = [.orange, .blue, .green, .pink, .purple, .teal, .yellow, .red]
    func done(on date: Date) -> Bool { days.contains(WidgetDays.key(date)) }
}

@MainActor
enum WHabits {
    static let symbols = ["drop.fill", "book.fill", "figure.run", "bed.double.fill", "leaf.fill", "brain.head.profile",
                          "dumbbell.fill", "pencil", "music.note", "pills.fill", "fork.knife", "sun.max.fill"]

    static let store = PersistedStore<[WHabit]>(name: "widgets-habits", default: [
        WHabit(name: "Drink water", symbol: "drop.fill", colorIndex: 1),
        WHabit(name: "Read", symbol: "book.fill", colorIndex: 0),
        WHabit(name: "Move", symbol: "figure.run", colorIndex: 2),
    ])

    static func toggle(_ id: UUID, on date: Date = Date()) {
        guard let i = store.value.firstIndex(where: { $0.id == id }) else { return }
        let key = WidgetDays.key(date)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            if let j = store.value[i].days.firstIndex(of: key) {
                store.value[i].days.remove(at: j)
            } else {
                store.value[i].days.append(key)
                // Keep about a year of history.
                if store.value[i].days.count > 400 { store.value[i].days = Array(store.value[i].days.sorted().suffix(400)) }
            }
        }
    }

    static func add(_ name: String, symbol: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        store.value.append(WHabit(name: n, symbol: symbol, colorIndex: store.value.count))
    }

    static func delete(_ id: UUID) { store.value.removeAll { $0.id == id } }
}

struct WHabitsTile: View {
    let ctx: WidgetContext
    @ObservedObject private var store = WHabits.store

    var body: some View {
        let m = WM(ctx)
        TimelineView(.everyMinute) { tl in
            let habits = store.value
            let done = habits.filter { $0.done(on: tl.date) }.count
            WTile(ctx, padding: m.short * 0.09) {
                if habits.isEmpty {
                    WTileMessage(m: m, symbol: "flame", text: "Add a habit", color: .orange)
                } else if m.isSmall {
                    ZStack {
                        WRing(progress: Double(done) / Double(habits.count), color: .orange, lineWidth: m.short * 0.075)
                        VStack(spacing: 0) {
                            Image(systemName: "flame.fill").font(.system(size: m.short * 0.14)).foregroundStyle(.orange)
                            Text("\(done)/\(habits.count)").font(m.font(0.2, .bold)).monospacedDigit()
                        }
                    }
                    .padding(m.short * 0.03)
                } else {
                    let count = m.isLarge ? 6 : 3
                    m.axis(spacing: m.short * 0.06) {
                        ForEach(habits.prefix(count)) { h in
                            let isDone = h.done(on: tl.date)
                            Button { WHabits.toggle(h.id) } label: {
                                VStack(spacing: m.short * 0.03) {
                                    ZStack {
                                        Circle().fill(isDone ? AnyShapeStyle(h.color.gradient) : AnyShapeStyle(h.color.opacity(0.15)))
                                        Circle().strokeBorder(h.color.opacity(isDone ? 0 : 0.6), lineWidth: 1.5)
                                        Image(systemName: isDone ? "checkmark" : h.symbol)
                                            .font(.system(size: m.short * 0.16, weight: .bold))
                                            .foregroundStyle(isDone ? Color.white : h.color)
                                    }
                                    .frame(width: m.short * 0.44, height: m.short * 0.44)
                                    let streak = WidgetDays.currentStreak(h.daySet, today: tl.date)
                                    Text(streak > 0 ? "\(streak)🔥" : h.name)
                                        .font(m.font(0.12, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                            .buttonStyle(WPressStyle())
                            .help(h.name)
                        }
                    }
                }
            }
        }
    }
}

struct WHabitsExpanded: View {
    @ObservedObject private var store = WHabits.store
    @State private var draft = ""
    @State private var symbol = "star.fill"

    var body: some View {
        let today = Date()
        let days = (0..<7).reversed().compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: today) }
        WPopover("Habits", symbol: "flame.fill", color: .orange,
                 subtitle: "\(store.value.filter { $0.done(on: today) }.count) of \(store.value.count) done today") {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Menu {
                        ForEach(WHabits.symbols, id: \.self) { s in
                            Button { symbol = s } label: { Image(systemName: s) }
                        }
                    } label: { Image(systemName: symbol) }
                    .menuStyle(.borderlessButton).fixedSize()
                    TextField("New habit", text: $draft).textFieldStyle(.roundedBorder)
                        .onSubmit { WHabits.add(draft, symbol: symbol); draft = "" }
                    WCircleButton(symbol: "plus", size: 24, tint: .orange, filled: true) { WHabits.add(draft, symbol: symbol); draft = "" }
                }
                .background(WKeyFocusEnabler())
                HStack(spacing: 0) {
                    Spacer()
                    ForEach(days, id: \.self) { d in
                        Text(WTime.formatter("EEEEE").string(from: d)).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 22)
                    }
                }
                .padding(.horizontal, 8)
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(store.value) { h in
                            HStack(spacing: 6) {
                                Image(systemName: h.symbol).foregroundStyle(h.color).frame(width: 18)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(h.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    Text("\(WidgetDays.currentStreak(h.daySet, today: today)) day streak · best \(WidgetDays.bestStreak(h.daySet))")
                                        .font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 2)
                                ForEach(days, id: \.self) { d in
                                    let on = h.done(on: d)
                                    Button { WHabits.toggle(h.id, on: d) } label: {
                                        Circle().fill(on ? AnyShapeStyle(h.color) : AnyShapeStyle(Color.primary.opacity(0.08)))
                                            .overlay(Calendar.current.isDateInToday(d) ? Circle().strokeBorder(h.color, lineWidth: 1.2) : nil)
                                            .frame(width: 16, height: 16).frame(width: 22)
                                    }
                                    .buttonStyle(WPressStyle())
                                }
                            }
                            .padding(.vertical, 5).padding(.horizontal, 8)
                            .background(WRowCard(radius: 8))
                            .contextMenu {
                                Button("Delete “\(h.name)”", role: .destructive) { WHabits.delete(h.id) }
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                Text("Right-click a habit to delete it.").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
    }
}
