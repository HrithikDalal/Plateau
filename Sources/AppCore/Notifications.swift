import Foundation

/// The things Plateau can notify about. Each is one switch in Settings.
/// (Design after Aryan Jasala's planner, rebuilt for this code.)
public enum NotificationKind: String, CaseIterable, Codable, Sendable, Hashable {
    case limitReached, topUpDone, dischargeDone, calibrationDone, tooWarm, weakCharger, helperProblem, featureChecks

    public var title: String {
        switch self {
        case .limitReached: return "Limit reached"
        case .topUpDone: return "Top up done"
        case .dischargeDone: return "Discharge done"
        case .calibrationDone: return "Calibration done"
        case .tooWarm: return "Battery too warm"
        case .weakCharger: return "Charger too weak"
        case .helperProblem: return "Helper problem"
        case .featureChecks: return "Feature checks"
        }
    }

    public var detail: String {
        switch self {
        case .limitReached: return "When charging stops at your limit."
        case .topUpDone: return "When Top up reaches 100%."
        case .dischargeDone: return "When a discharge you started or scheduled reaches its target."
        case .calibrationDone: return "When a calibration run finishes."
        case .tooWarm: return "When heat protection pauses charging."
        case .weakCharger: return "When the charger is rated below what the Mac draws, for over a minute."
        case .helperProblem: return "When Plateau loses its helper for over a minute, or the helper is a different version."
        case .featureChecks: return "When a check on this Mac switches a feature on, or a feature doesn't pass its check."
        }
    }

    /// On until switched off: problems, and the end of something the user started. Limit reached
    /// would come every day, so it starts off.
    public var onByDefault: Bool { self != .limitReached }

    /// The least time between two posts of this kind, so a state that flaps doesn't repeat itself.
    public var minimumInterval: TimeInterval {
        switch self {
        case .limitReached, .weakCharger: return 3600
        case .topUpDone, .dischargeDone, .calibrationDone: return 600
        case .tooWarm, .helperProblem: return 1800
        // Posted by the app from the helper's status (`SetupNotices`), once per result: no rate limit.
        case .featureChecks: return 0
        }
    }
}

public struct NotificationSettings: Codable, Equatable, Sendable {
    /// Only the switches the user changed, so a kind added later takes its own default.
    private var overrides: [String: Bool] = [:]
    /// Post while the simulator is on. Off: the simulator's pretend events stay on screen.
    public var notifyInSimulation = false

    public init() {}

    public func isOn(_ kind: NotificationKind) -> Bool { overrides[kind.rawValue] ?? kind.onByDefault }

    public mutating func set(_ kind: NotificationKind, on: Bool) {
        overrides[kind.rawValue] = on == kind.onByDefault ? nil : on
    }

    private enum CodingKeys: String, CodingKey { case overrides, notifyInSimulation }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let saved = (try? c.decodeIfPresent([String: Bool].self, forKey: .overrides)) ?? nil
        // Keep only kinds this version knows, and only where they differ from the default.
        for kind in NotificationKind.allCases { if let on = saved?[kind.rawValue] { set(kind, on: on) } }
        notifyInSimulation = ((try? c.decodeIfPresent(Bool.self, forKey: .notifyInSimulation)) ?? nil) ?? false
    }
}

/// What is wrong between the app and its helper.
public enum HelperProblem: String, Equatable, Sendable {
    /// The helper was connected and has been unreachable for over a minute, or has gone.
    case lostContact
    /// The helper speaks another protocol version.
    case protocolMismatch
}

/// The part of the app's state that notifications are decided from, taken once per reading.
public struct NotificationState: Equatable, Sendable {
    public var mode: ControlMode
    public var percent: Int
    public var chargeLimit: Int
    /// Where the discharge in progress stops. Nil when none is.
    public var dischargeTarget: Int?
    public var lastCalibrationCompleted: Date?
    public var weakCharger: Bool
    public var helperProblem: HelperProblem?
    /// Something really pauses charging at this level: Plateau's helper, macOS's own limit, or the
    /// simulator. Without it, "holding" is only what Plateau asked for, and the charger keeps going.
    public var limitEnforced: Bool
    /// Heat protection has really stopped the charge (not a pause on its way, or refused), and the battery
    /// hasn't cooled since. Nil: as `mode` says.
    public var heatPaused: Bool?
    /// The battery has really charged since it was last held at the limit: resting there it can drop a
    /// point and come back without charging.
    public var hasCharged: Bool
    /// This Top up has already reached 100%: it stays on until you unplug, and tops up again there.
    public var topUpReachedFull: Bool

    public init(mode: ControlMode, percent: Int, chargeLimit: Int, dischargeTarget: Int? = nil,
                lastCalibrationCompleted: Date? = nil, weakCharger: Bool = false, helperProblem: HelperProblem? = nil,
                limitEnforced: Bool = true, heatPaused: Bool? = nil, hasCharged: Bool = true, topUpReachedFull: Bool = false) {
        self.mode = mode
        self.percent = percent
        self.chargeLimit = chargeLimit
        self.dischargeTarget = dischargeTarget
        self.lastCalibrationCompleted = lastCalibrationCompleted
        self.weakCharger = weakCharger
        self.helperProblem = helperProblem
        self.limitEnforced = limitEnforced
        self.heatPaused = heatPaused
        self.hasCharged = hasCharged
        self.topUpReachedFull = topUpReachedFull
    }
}

public struct PlateauNotification: Equatable, Sendable {
    public var kind: NotificationKind
    public var title: String
    public var body: String
}

/// Posts notifications. The app's port asks macOS for permission on its first post; tests fake it.
public protocol NotificationPort: AnyObject {
    func post(_ note: PlateauNotification)
}

/// Decides what to post from one reading to the next. No I/O: the caller hands the result to a port.
public struct NotificationPlanner: Codable, Equatable, Sendable {
    /// When each kind was last posted. Saved with the app's state so a relaunch keeps the rate limit.
    private var lastPosted: [String: Date] = [:]
    /// The same for the simulator, in memory only: pretend events must not hold back a real one.
    private var lastPostedInSimulation: [String: Date] = [:]

    public init() {}

    /// Equal when what gets saved is equal, so a simulated post doesn't trigger a save.
    public static func == (lhs: NotificationPlanner, rhs: NotificationPlanner) -> Bool { lhs.lastPosted == rhs.lastPosted }

    private enum CodingKeys: String, CodingKey { case lastPosted }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastPosted = ((try? c.decodeIfPresent([String: Date].self, forKey: .lastPosted)) ?? nil) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lastPosted, forKey: .lastPosted)
    }

    /// - Parameter previous: the reading before this one. Nil on the first, which only sets the
    ///   baseline: a condition already true at launch is on screen, and isn't news.
    public mutating func plan(previous: NotificationState?, current: NotificationState, settings: NotificationSettings,
                              isSimulation: Bool, now: Date) -> [PlateauNotification] {
        guard let previous, !isSimulation || settings.notifyInSimulation else { return [] }
        var posts: [PlateauNotification] = []
        for kind in NotificationKind.allCases where settings.isOn(kind) {
            guard let note = Self.transition(kind, from: previous, to: current) else { continue }
            let key = kind == .helperProblem ? "helperProblem.\(current.helperProblem?.rawValue ?? "")" : kind.rawValue
            let last = isSimulation ? lastPostedInSimulation[key] : lastPosted[key]
            // A clock that stepped back (elapsed < 0) doesn't hold anything back.
            if let last, case let elapsed = now.timeIntervalSince(last), elapsed >= 0, elapsed < kind.minimumInterval { continue }
            if isSimulation { lastPostedInSimulation[key] = now } else { lastPosted[key] = now }
            posts.append(note)
        }
        return posts
    }

    /// Modes a discharge can end in without having reached its target.
    private static let interruptsDischarge: Set<ControlMode> = [.discharging, .onBattery, .heatPaused, .pausedByUser, .calibrating]

    static func transition(_ kind: NotificationKind, from old: NotificationState, to new: NotificationState) -> PlateauNotification? {
        func note(_ body: String) -> PlateauNotification { PlateauNotification(kind: kind, title: kind.title, body: body) }
        switch kind {
        case .limitReached:
            // A limit moved down onto the current level also holds charging: that isn't the battery arriving.
            guard old.mode == .charging, new.mode == .holding, new.limitEnforced, old.hasCharged,
                  old.chargeLimit == new.chargeLimit, old.percent < new.chargeLimit else { return nil }
            return note("Charging stopped at the \(new.chargeLimit)% limit.")
        case .topUpDone:
            guard old.mode == .topUp, new.mode == .full, !old.topUpReachedFull else { return nil }
            return note("The battery is at 100%.")
        case .dischargeDone:
            guard old.mode == .discharging, let target = old.dischargeTarget,
                  new.percent <= target, !interruptsDischarge.contains(new.mode) else { return nil }
            return note("The battery is down to \(target)%.")
        case .calibrationDone:
            guard let done = new.lastCalibrationCompleted, done != old.lastCalibrationCompleted else { return nil }
            return note("The battery gauge has been through a full cycle.")
        case .tooWarm:
            func paused(_ s: NotificationState) -> Bool { s.heatPaused ?? (s.mode == .heatPaused) }
            guard !paused(old), paused(new) else { return nil }
            return note("Charging is paused to let the battery cool down.")
        case .weakCharger:
            guard !old.weakCharger, new.weakCharger else { return nil }
            return note("The Mac is drawing more than this charger is rated for, so the battery may lose charge while plugged in.")
        case .helperProblem:
            guard let problem = new.helperProblem, problem != old.helperProblem else { return nil }
            switch problem {
            case .lostContact: return note("Plateau lost contact with its helper, so it can't change charging. Open Hardware & Safety in Plateau to get it back. macOS's own settings still apply.")
            case .protocolMismatch: return note(HelperConnection.incompatible(nil).label)
            }
        case .featureChecks:
            return nil   // from the helper's setup status, not from a battery reading
        }
    }
}
