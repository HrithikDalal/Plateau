import Foundation

/// What Plateau knows about macOS's own Charge Limit from its `pmset -g battlimit` readings, and what a
/// limit Plateau sent is still waiting for. Pure decisions: no I/O and no clock of its own. AppModel reads
/// macOS, sends to the helper and saves.
public struct MacOSLimitTracker: Equatable, Sendable {
    /// The last limit macOS reported, saved with Plateau's state, so a launch on battery while macOS is
    /// silent still knows the limit. Replaced by macOS's next report.
    public struct ReportedLimit: Codable, Equatable, Sendable {
        /// The limit macOS held, or nil when it held none.
        public var limit: Int?
        public var reason: String?
        public var at: Date
        public init(limit: Int?, reason: String?, at: Date) { self.limit = limit; self.reason = reason; self.at = at }
    }

    /// A limit sent to macOS and not yet seen in `battlimit`, with when it was sent.
    public struct Pending: Equatable, Sendable {
        public var value: Int
        public var sentAt: Date
        public init(value: Int, sentAt: Date) { self.value = value; self.sentAt = sentAt }
    }

    /// A limit sent while the battery was charging that macOS hasn't taken yet. macOS takes a new limit
    /// mid-charge only at the battery's next percent change or once charging stops (seen on this Mac on
    /// 2026-12-18, about 4 minutes; also described by `batt`). Not a failure while that's still to come.
    public struct Awaiting: Equatable, Sendable {
        public var value: Int
        public var fromPercent: Int
        public var sentAt: Date
        /// When the percent changed or charging stopped; macOS then gets `awaitingGrace`.
        public var triggeredAt: Date?
        public init(value: Int, fromPercent: Int, sentAt: Date, triggeredAt: Date? = nil) {
            self.value = value; self.fromPercent = fromPercent; self.sentAt = sentAt; self.triggeredAt = triggeredAt
        }
    }

    /// The battery as the reading found it.
    public struct Battery: Equatable, Sendable {
        public var percent: Int
        public var pluggedIn: Bool
        public var charging: Bool
        public init(percent: Int, pluggedIn: Bool, charging: Bool) { self.percent = percent; self.pluggedIn = pluggedIn; self.charging = charging }
    }

    /// What a reading means for the rest of the app.
    public struct Outcome: Equatable, Sendable {
        /// A sent limit macOS hasn't taken, in words for the user.
        public var message: String?
        /// `lastReported` changed and should be saved.
        public var reportChanged = false
    }

    /// How long a good reading stands in for failed re-reads.
    public static let grace: TimeInterval = 300
    /// How long a sent limit is shown before `battlimit` must confirm it.
    public static let pendingWindow: TimeInterval = 30
    public static let awaitingGrace: TimeInterval = 90
    /// The longest Plateau waits with neither happening: on a weak charger under load a percent can take
    /// most of an hour.
    public static let awaitingCap: TimeInterval = 3600
    public static let notReportedOnBattery = "macOS isn't reporting its Charge Limit on battery right now"

    /// macOS's own charge limit as last read (nil: not read yet).
    public var reading: SystemChargeLimit?
    /// When a good (not unknown) reading last came in.
    public private(set) var lastGood = Date.distantPast
    /// True while on battery, when `reading` is an earlier report kept through macOS's silence.
    public private(set) var fromEarlierReport = false
    public var lastReported: ReportedLimit?
    public var pending: Pending?
    public var awaiting: Awaiting?
    /// When the clock was last seen here: for `followClock`.
    private var lastSeen: Date?
    /// Readings come at least once a minute. A longer step is the clock being changed, or the Mac asleep.
    private static let longestStep: TimeInterval = 300

    public init() {}

    /// The waiting times count time in which macOS could be read: a clock that was changed, or a night
    /// asleep, moves them along instead of using them up (or stretching them by hours).
    private mutating func followClock(_ now: Date) {
        defer { lastSeen = now }
        guard let step = lastSeen.map({ now.timeIntervalSince($0) }), step < 0 || step > Self.longestStep else { return }
        pending?.sentAt += step
        awaiting?.sentAt += step
        if let at = awaiting?.triggeredAt { awaiting?.triggeredAt = at + step }
        if step < 0 { lastGood = min(lastGood, now) }
    }

    public static func shown(_ limit: Int?) -> String { limit.map { "\($0)%" } ?? "no limit" }

    /// How often to read macOS's limit: once a minute normally; every 5 s while a sent limit is waiting
    /// to show up; every 15 s on the charger while one waits for the next percent.
    public func readInterval(onCharger: Bool) -> TimeInterval {
        pending != nil ? 5 : (awaiting != nil && onCharger) ? 15 : 60
    }

    /// A limit was just sent to macOS.
    public mutating func sent(_ value: Int, at now: Date) {
        pending = Pending(value: value, sentAt: now)
        awaiting = nil
        lastSeen = now
    }

    /// Keeps the last good reading through brief failures (a pmset timeout), so one bad read doesn't
    /// unlock the limit controls or change what the controller plans around.
    public mutating func absorb(_ reading: SystemChargeLimit, battery: Battery?, now: Date) -> Outcome {
        var out = Outcome()
        followClock(now)
        if reading.reading == .none, let b = battery, !b.pluggedIn {
            absorbSilenceOnBattery(percent: b.percent, now: now)
            return out
        }
        fromEarlierReport = false
        if reading.isUnknown, let last = self.reading, !last.isUnknown, now.timeIntervalSince(lastGood) < Self.grace {
            return out
        }
        self.reading = reading
        if !reading.isUnknown { lastGood = now }
        if !reading.isUnknown { out.reportChanged = rememberReported(reading, now: now) }
        // A sent limit stops being "pending" once macOS reports it, or after the window. Not shown
        // while charging means it's waiting for the next percent, not that it failed.
        if let p = pending, reading.effectiveLimit == p.value || now.timeIntervalSince(p.sentAt) > Self.pendingWindow {
            if reading.effectiveLimit != p.value {
                // With no battery reading there's no telling whether it's mid-charge, and a failed read says
                // nothing about the limit: wait, as for a charging battery, rather than call it not taken.
                if reading.isUnknown || battery.map({ $0.pluggedIn && $0.charging }) ?? true {
                    awaiting = Awaiting(value: p.value, fromPercent: battery?.percent ?? -1, sentAt: p.sentAt)
                } else {
                    out.message = "macOS hasn't shown the \(p.value)% limit yet; it reports \(Self.shown(reading.effectiveLimit))."
                }
            }
            pending = nil
        }
        if reading.isUnknown {
            // The grace and the cap start again once macOS can be read.
            awaiting?.sentAt = now
            awaiting?.triggeredAt = nil
        }
        if var a = awaiting, !reading.isUnknown {
            if reading.effectiveLimit == a.value {
                awaiting = nil
                return out
            }
            if let b = battery {
                if b.percent == a.fromPercent && b.charging && b.pluggedIn {
                    a.triggeredAt = nil     // still the same charge: one odd "not charging" reading doesn't count
                } else if a.triggeredAt == nil {
                    a.triggeredAt = now
                }
            }
            let overdue = a.triggeredAt.map { now.timeIntervalSince($0) > Self.awaitingGrace } ?? false
            if overdue || now.timeIntervalSince(a.sentAt) > Self.awaitingCap {
                out.message = "macOS hasn't taken the \(a.value)% Charge Limit; it still reports \(Self.shown(reading.effectiveLimit)). "
                    + (a.value < SystemChargeLimit.systemSettingsMinimum
                       ? "This Mac may not take limits under 80%: try 80% or more."
                       : "Set it in System Settings → Battery → Charging.")
                awaiting = nil
            } else {
                awaiting = a
            }
        }
        return out
    }

    /// "No limit" on battery is macOS saying nothing, not a limit switched off. Keep the last reading
    /// taken on the charger, and let a limit Plateau sent wait for the charger instead of failing.
    private mutating func absorbSilenceOnBattery(percent: Int, now: Date) {
        if let last = reading, !last.isUnknown {
            fromEarlierReport = true
            lastGood = now          // still the best knowledge; the helper re-checks before a put-back
        } else if let saved = lastReported {
            // Started on battery while macOS is silent: go by the last report, saved with the state.
            reading = saved.limit.map {
                SystemChargeLimit(.limits([.init(soc: $0, reason: saved.reason, terminated: false)]))
            } ?? SystemChargeLimit(.none)
            fromEarlierReport = true
            lastGood = now
        } else {
            reading = SystemChargeLimit(.unknown(Self.notReportedOnBattery))
            fromEarlierReport = false
        }
        if let p = pending {
            awaiting = Awaiting(value: p.value, fromPercent: percent, sentAt: now)
            pending = nil
        } else if var a = awaiting {
            // The grace and the cap count from when the charger is back, not while macOS can't show it.
            a.sentAt = now
            a.fromPercent = percent
            a.triggeredAt = nil
            awaiting = a
        }
    }

    /// Records macOS's latest report; true when it differs from the one saved.
    private mutating func rememberReported(_ reading: SystemChargeLimit, now: Date) -> Bool {
        let limit = reading.effectiveLimit
        let reason = reading.isManual ? "manualChargeLimit" : nil
        let changed = lastReported?.limit != limit || lastReported?.reason != reason
        lastReported = ReportedLimit(limit: limit, reason: reason, at: now)
        return changed
    }
}
