import Foundation

/// Four-phase calibration: charge to full → discharge to a low level → charge to full → discharge back to the limit.
/// A charge phase only completes when the battery reports itself actually full.
public struct CalibrationRun: Codable, Equatable, Sendable {
    public enum Phase: Int, Codable, CaseIterable, Sendable {
        case chargeToFull = 0, dischargeToLow, rechargeToFull, returnToLimit, done

        public var title: String {
            switch self {
            case .chargeToFull: return "Charge to 100%"
            case .dischargeToLow: return "Discharge to low level"
            case .rechargeToFull: return "Charge to 100% again"
            case .returnToLimit: return "Discharge to charge limit"
            case .done: return "Complete"
            }
        }
    }

    public var phase: Phase = .chargeToFull
    public let startedAt: Date
    public var phaseStartedAt: Date
    public let lowTarget: Int
    /// The highest charge of this charge phase and since when, while plugged in. Nil: not charging it now
    /// (unplugged, a discharge phase), or a run saved before this existed.
    public private(set) var progress: Progress?

    public struct Progress: Codable, Equatable, Sendable {
        public var percent: Int
        public var at: Date
    }

    public init(startedAt: Date, lowTarget: Int = 10) {
        self.startedAt = startedAt
        self.phaseStartedAt = startedAt
        self.lowTarget = lowTarget
    }

    public var isFinished: Bool { phase == .done }

    /// No progress for this long in a charge phase suggests something else (e.g. macOS's own
    /// charge limit or Optimized Charging) is stopping the battery short of 100%.
    public static let stallInterval: TimeInterval = 4 * 3600

    public func isStalled(now: Date) -> Bool {
        (phase == .chargeToFull || phase == .rechargeToFull) && now.timeIntervalSince(progress?.at ?? phaseStartedAt) > Self.stallInterval
    }

    /// The hours asleep or not running (perhaps unplugged) aren't hours without progress: the clock starts
    /// again, unless the run was stalled before them.
    public mutating func resume(after pausedAt: Date? = nil) {
        if let pausedAt, isStalled(now: pausedAt) { return }
        progress = nil
    }

    /// Advances the phase if its goal is met and returns the hardware request for the current phase.
    public mutating func step(_ s: BatterySnapshot, limit: Int, now: Date) -> ControlOutput {
        func advance(to p: Phase) { phase = p; phaseStartedAt = now; progress = nil }

        // Evaluate completion repeatedly so one reading can cross several phases (e.g. already full).
        var guardCount = 0
        while guardCount < 5 {
            guardCount += 1
            switch phase {
            case .chargeToFull where s.isFull: advance(to: .dischargeToLow)
            case .dischargeToLow where s.percent <= lowTarget: advance(to: .rechargeToFull)
            case .rechargeToFull where s.isFull: advance(to: .returnToLimit)
            case .returnToLimit where s.percent <= limit || limit >= 100: advance(to: .done)
            default: guardCount = 99
            }
        }

        if !s.isPluggedIn || (phase != .chargeToFull && phase != .rechargeToFull) { progress = nil }
        else if s.percent > progress?.percent ?? -1 { progress = Progress(percent: s.percent, at: now) }

        let label = "Calibration step \(phase.rawValue + 1) of 4, \(phase.title.prefix(1).lowercased() + phase.title.dropFirst())"
        // Awake only while it can make progress: plugged in (a discharge step counts as plugged in while
        // the charger is held off) and not stalled.
        let awake = s.isPluggedIn && !isStalled(now: now)
        switch phase {
        case .chargeToFull, .rechargeToFull:
            return ControlOutput(allowCharging: true, adapterEnabled: true, preventSleep: awake,
                                 mode: .calibrating, reason: s.isPluggedIn ? label : "\(label): plug in to continue")
        case .dischargeToLow, .returnToLimit:
            return ControlOutput(allowCharging: false, adapterEnabled: false, preventSleep: awake,
                                 mode: .calibrating, reason: label)
        case .done:
            return ControlOutput(allowCharging: false, adapterEnabled: true, mode: .holding, reason: "Calibration complete")
        }
    }
}
