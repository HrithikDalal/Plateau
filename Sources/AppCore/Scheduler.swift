import Foundation

public enum ScheduleAction: Codable, Equatable, Hashable, Sendable {
    case setChargeLimit(Int)
    case startCalibration
    case topUp
    case pauseCharging          // until it's resumed, unplugged or Plateau quits
    case dischargeTo(Int)
    case lowPowerMode(Bool)

    public var title: String {
        switch self {
        case .setChargeLimit(let v): return "Set charge limit to \(v)%"
        case .startCalibration: return "Calibrate"
        case .topUp: return "Top up to 100%"
        case .pauseCharging: return "Pause charging"
        case .dischargeTo(let v): return "Discharge to \(v)%"
        case .lowPowerMode(let on): return on ? "Turn on Low Power Mode" : "Turn off Low Power Mode"
        }
    }
}

public enum RepeatRule: Codable, Equatable, Hashable, Sendable {
    case once
    case daily
    case weekdays
    /// Calendar weekday numbers: 1 = Sunday … 7 = Saturday.
    case weekly(Set<Int>)
    case everyTwoWeeks
    case monthly
    case yearly

    public var title: String {
        switch self {
        case .once: return "Once"
        case .daily: return "Daily"
        case .weekdays: return "Weekdays"
        case .weekly(let days):
            let names = Calendar(identifier: .gregorian).shortWeekdaySymbols
            return "Weekly on " + days.filter { (1...7).contains($0) }.sorted().map { names[$0 - 1] }.joined(separator: ", ")
        case .everyTwoWeeks: return "Every 2 weeks"
        case .monthly: return "Monthly"
        case .yearly: return "Yearly"
        }
    }
}

public struct ScheduledTask: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var action: ScheduleAction
    public var start: Date
    public var rule: RepeatRule
    public var enabled: Bool
    /// The occurrence most recently handled (run or skipped).
    public var lastHandledOccurrence: Date?

    public init(id: UUID = UUID(), action: ScheduleAction, start: Date, rule: RepeatRule, enabled: Bool = true) {
        self.id = id
        self.action = action
        self.start = start
        self.rule = rule
        self.enabled = enabled
    }

    /// After the Mac's time zone changed: a repeating task keeps its time of day (01:00 stays 01:00), as it
    /// does when the clocks change. One that runs once keeps its moment, so a flight can't carry the Mac past it.
    public func moved(from old: TimeZone, to new: TimeZone) -> ScheduledTask {
        guard rule != .once else { return self }
        func moved(_ date: Date) -> Date {
            let clock = date.addingTimeInterval(TimeInterval(old.secondsFromGMT(for: date)))
            let near = clock.addingTimeInterval(-TimeInterval(new.secondsFromGMT(for: clock)))
            return clock.addingTimeInterval(-TimeInterval(new.secondsFromGMT(for: near)))
        }
        var t = self
        t.start = moved(start)
        t.lastHandledOccurrence = lastHandledOccurrence.map(moved)   // the same day's time isn't due again
        return t
    }
}

public struct ScheduleLogEntry: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var taskID: UUID
    public var action: ScheduleAction
    public var occurrence: Date
    public var ranAt: Date
    public var outcome: String

    public init(taskID: UUID, action: ScheduleAction, occurrence: Date, ranAt: Date, outcome: String) {
        self.taskID = taskID
        self.action = action
        self.occurrence = occurrence
        self.ranAt = ranAt
        self.outcome = outcome
    }
}

public struct Scheduler: Sendable {
    public var calendar: Calendar
    /// A task is "on time" if it is noticed within this window; otherwise it counts as missed.
    public var grace: TimeInterval = 10 * 60

    public init(calendar: Calendar = .current) { self.calendar = calendar }

    /// The n-th candidate date for a rule. Computed from `start` each time (not cumulatively), so
    /// monthly tasks on the 31st land on the last day of shorter months without drifting.
    private func candidate(_ task: ScheduledTask, index k: Int) -> Date? {
        switch task.rule {
        case .once: return k == 0 ? task.start : nil
        case .daily, .weekdays, .weekly: return calendar.date(byAdding: .day, value: k, to: task.start)
        case .everyTwoWeeks: return calendar.date(byAdding: .day, value: 14 * k, to: task.start)
        case .monthly: return calendar.date(byAdding: .month, value: k, to: task.start)
        case .yearly: return calendar.date(byAdding: .year, value: k, to: task.start)
        }
    }

    private func matches(_ task: ScheduledTask, _ date: Date) -> Bool {
        let wd = calendar.component(.weekday, from: date)
        switch task.rule {
        case .weekdays: return (2...6).contains(wd)
        case .weekly(let saved):
            // Days outside 1–7 (a hand edit) are ignored, so the search for the next one always ends.
            let days = saved.filter { (1...7).contains($0) }
            return days.isEmpty ? wd == calendar.component(.weekday, from: task.start) : days.contains(wd)
        default: return true
        }
    }

    /// Rough index to start searching from so long-running schedules stay cheap.
    private func startIndex(_ task: ScheduledTask, near date: Date) -> Int {
        let days = Int(date.timeIntervalSince(task.start) / 86_400)
        guard days > 2 else { return 0 }
        switch task.rule {
        case .once: return 0
        case .daily, .weekdays, .weekly: return days - 2
        case .everyTwoWeeks: return max(0, days / 14 - 1)
        case .monthly: return max(0, days / 31 - 1)
        case .yearly: return max(0, days / 366 - 1)
        }
    }

    /// First occurrence strictly after `date`.
    public func nextOccurrence(of task: ScheduledTask, after date: Date) -> Date? {
        var k = startIndex(task, near: date)
        while k < 100_000 {
            guard let c = candidate(task, index: k) else { return nil }
            if c > date && matches(task, c) { return c }
            k += 1
        }
        return nil
    }

    /// Latest occurrence in (lowerBound, upTo].
    public func latestOccurrence(of task: ScheduledTask, after lowerBound: Date?, upTo now: Date) -> Date? {
        var cursor = lowerBound ?? task.start.addingTimeInterval(-1)
        var latest: Date?
        while let next = nextOccurrence(of: task, after: cursor), next <= now {
            latest = next
            cursor = next
        }
        return latest
    }

    /// The widest gap between two places' clocks: how far ahead of now a handled occurrence can be after a flight.
    static let widestZoneGap: TimeInterval = 26 * 3600

    /// Occurrences up to here are dealt with. One handled further ahead than a flight explains was handled
    /// while the clock was wrong: without this the task would wait, silently, until that date.
    private func handledUpTo(_ task: ScheduledTask, now: Date) -> Date? {
        guard let handled = task.lastHandledOccurrence else { return nil }
        if handled.timeIntervalSince(now) > Self.widestZoneGap { return now.addingTimeInterval(-grace) }
        return handled.addingTimeInterval(1)    // a moved time can differ in its last decimals
    }

    /// When the task really runs next: never at a time already dealt with. Nil while it's switched off.
    public func next(_ task: ScheduledTask, now: Date) -> Date? {
        guard task.enabled else { return nil }
        return nextOccurrence(of: task, after: max(now, handledUpTo(task, now: now) ?? now))
    }

    public enum Disposition: Equatable, Sendable {
        case run(Date), skip(Date)
        public var occurrence: Date { switch self { case .run(let d), .skip(let d): return d } }
    }

    /// What to do with a task right now. Marks occurrences as handled in the returned task.
    public func evaluate(_ task: ScheduledTask, now: Date, catchUpMissed: Bool) -> (ScheduledTask, Disposition?) {
        guard task.enabled, let occ = latestOccurrence(of: task, after: handledUpTo(task, now: now), upTo: now) else {
            return (task, nil)
        }
        var updated = task
        updated.lastHandledOccurrence = occ
        if now.timeIntervalSince(occ) <= grace || catchUpMissed {
            return (updated, .run(occ))
        }
        return (updated, .skip(occ))
    }

    public static func monthlyCalibrationTemplate(start: Date) -> ScheduledTask {
        ScheduledTask(action: .startCalibration, start: start, rule: .monthly)
    }
}
