import Foundation

/// Pomodoro state machine. Pure and time-driven: every query takes `now`, so the state can be
/// persisted, restored after sleep, and unit-tested without timers.
public struct WidgetPomodoro: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable, CaseIterable {
        case work, shortBreak, longBreak
        public var isBreak: Bool { self != .work }
        public var title: String {
            switch self {
            case .work: return "Focus"
            case .shortBreak: return "Short break"
            case .longBreak: return "Long break"
            }
        }
    }

    public struct Config: Equatable, Sendable {
        public var work: TimeInterval
        public var shortBreak: TimeInterval
        public var longBreak: TimeInterval
        /// Work sessions before a long break.
        public var cyclesBeforeLongBreak: Int
        /// Automatically start the next phase when one finishes.
        public var autoStart: Bool

        public init(work: TimeInterval = 25 * 60, shortBreak: TimeInterval = 5 * 60, longBreak: TimeInterval = 15 * 60,
                    cyclesBeforeLongBreak: Int = 4, autoStart: Bool = true) {
            self.work = work
            self.shortBreak = shortBreak
            self.longBreak = longBreak
            self.cyclesBeforeLongBreak = max(1, cyclesBeforeLongBreak)
            self.autoStart = autoStart
        }

        public func length(of phase: Phase) -> TimeInterval {
            switch phase {
            case .work: return max(1, work)
            case .shortBreak: return max(1, shortBreak)
            case .longBreak: return max(1, longBreak)
            }
        }
    }

    public var phase: Phase = .work
    /// Work sessions completed in the current set (resets after a long break).
    public var completedInSet: Int = 0
    /// Work sessions completed today (for display).
    public var completedTotal: Int = 0
    /// Set while running.
    public var endDate: Date?
    /// Set while paused mid-phase.
    public var pausedRemaining: TimeInterval?

    public init() {}

    public var isRunning: Bool { endDate != nil }
    public var isIdle: Bool { endDate == nil && pausedRemaining == nil }

    public func remaining(at now: Date, config: Config) -> TimeInterval {
        if let endDate { return max(0, endDate.timeIntervalSince(now)) }
        if let pausedRemaining { return pausedRemaining }
        return config.length(of: phase)
    }

    /// 0 → 1 through the current phase.
    public func progress(at now: Date, config: Config) -> Double {
        let total = config.length(of: phase)
        return min(1, max(0, 1 - remaining(at: now, config: config) / total))
    }

    public mutating func start(at now: Date, config: Config) {
        guard endDate == nil else { return }
        endDate = now.addingTimeInterval(pausedRemaining ?? config.length(of: phase))
        pausedRemaining = nil
    }

    public mutating func pause(at now: Date) {
        guard let endDate else { return }
        pausedRemaining = max(0, endDate.timeIntervalSince(now))
        self.endDate = nil
    }

    public mutating func toggle(at now: Date, config: Config) {
        if isRunning { pause(at: now) } else { start(at: now, config: config) }
    }

    /// Back to an idle work phase; keeps today's total.
    public mutating func reset() {
        phase = .work
        completedInSet = 0
        endDate = nil
        pausedRemaining = nil
    }

    /// Ends the current phase immediately (counting a work phase only if `countWork`).
    public mutating func skip(at now: Date, config: Config, countWork: Bool = false) {
        advance(at: now, config: config, countWork: countWork, autoStart: isRunning)
    }

    /// Call periodically. Returns the phase that just finished, if any. Handles long gaps
    /// (e.g. after sleep) by finishing at most one phase per call.
    @discardableResult
    public mutating func tick(at now: Date, config: Config) -> Phase? {
        guard let endDate, now >= endDate else { return nil }
        let finished = phase
        // Chain from the scheduled end, not from `now`, so phases don't drift.
        advance(at: endDate, config: config, countWork: true, autoStart: config.autoStart)
        if let next = self.endDate, next <= now {
            // We slept through the next phase too; don't fire a burst — restart it from now.
            self.endDate = now.addingTimeInterval(config.length(of: phase))
        }
        return finished
    }

    /// The phase that follows the current one.
    public func nextPhase(config: Config, countingCurrent: Bool = true) -> Phase {
        switch phase {
        case .work:
            let done = completedInSet + (countingCurrent ? 1 : 0)
            return done >= config.cyclesBeforeLongBreak ? .longBreak : .shortBreak
        case .shortBreak, .longBreak:
            return .work
        }
    }

    private mutating func advance(at now: Date, config: Config, countWork: Bool, autoStart: Bool) {
        let next = nextPhase(config: config, countingCurrent: countWork)
        if phase == .work, countWork {
            completedInSet += 1
            completedTotal += 1
        }
        if phase == .longBreak { completedInSet = 0 }
        phase = next
        pausedRemaining = nil
        endDate = autoStart ? now.addingTimeInterval(config.length(of: next)) : nil
    }
}
