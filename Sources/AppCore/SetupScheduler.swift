import Foundation

/// Decides which setup check the app asks the helper for next, on its own, while Plateau runs
/// (docs/superpowers/specs/2026-12-22-one-password-setup-design.md): one at a time, in
/// `SetupFeature`'s order, and only once that check's conditions have held
/// for `settleSeconds`, so a check never starts on a passing moment.
///
/// A feature is checked when it has no result, its pass no longer counts (macOS updated, or the check's
/// version went up), it was refused (a condition wasn't met) or stopped by something other than the
/// person. A failure, a switch-off by the person, or a restore still being followed is left alone. An
/// offer isn't repeated for the same feature within `offerGap` on the same macOS build: the helper
/// allows one start per feature per hour.
public struct SetupScheduler: Sendable {
    public static let settleSeconds: TimeInterval = 120
    /// A minute over the helper's hour (`SetupCheckRunner.startGap`). The helper times its hour from when
    /// a request reaches it, a moment after the tick that made the offer; ticks divide the hour, so an
    /// offer at exactly the hour could arrive a millisecond early, be refused, and wait another hour.
    public static let offerGap: TimeInterval = 3600 + 60
    /// The charger check's floor (`AdapterVerification.minimumPercent` in the helper).
    public static let chargerCheckMinimumPercent = 30
    /// The limit-on form raises macOS's limit by this much and needs the battery at most `underLimit`
    /// points under the limit (macOS holds it there without charging) and at least `headroom` below the
    /// raised one (`MacOSLimitVerification.raiseBy`/`underLimit`/`headroom` in the helper).
    public static let raiseBy = 10, underLimit = 3, headroom = 5
    /// The no-limit form (`MacOSLimitVerification.noLimitMinimumPercent`, `chargingMA`).
    public static let noLimitMinimumPercent = 85, chargingMA = 100

    private struct Offer: Sendable { var at: Date; var stamp: String }
    private var conditionsSince: [SetupFeature: Date] = [:]
    private var offered: [SetupFeature: Offer] = [:]
    /// Whether the no-limit form of the limit check may be offered.
    public var noLimitApproved = SetupFeature.noLimitFormApproved

    public init() {}

    /// Whether `record` asks for a check now, on this macOS build.
    public static func needsCheck(_ record: CheckRecord?, stamp: String) -> Bool {
        guard let record else { return true }
        if record.switchedOffByYou { return false }
        switch record.result {
        case .passed: return !record.stillCounts(stamp: stamp)
        case .refused: return true
        case .stopped: return record.detail != CheckRecord.stoppedByYou
        case .failed, .restoring: return false
        }
    }

    /// The feature to check now, if any. Call it every tick: it keeps track of how long each
    /// feature's conditions have held. `onTrial`: features already on, being confirmed in ordinary use
    /// (`WritePolicy.Trial`), so their checks aren't asked for.
    public mutating func next(status: SetupStatus, battery: BatterySnapshot?, macOSLimit: SystemChargeLimit?,
                              busy: Bool, onTrial: Set<SetupFeature> = [], stamp: String, now: Date) -> SetupFeature? {
        for f in SetupFeature.allCases {
            if Self.waiting(for: f, battery: battery, macOSLimit: macOSLimit, noLimitApproved: noLimitApproved) == nil {
                if conditionsSince[f] == nil || now < conditionsSince[f]! { conditionsSince[f] = now }
            } else {
                conditionsSince[f] = nil
            }
        }
        guard !busy, status.running == nil else { return nil }
        for f in SetupFeature.allCases {
            guard !onTrial.contains(f), let state = status.state(f), state.consented, Self.needsCheck(state.record, stamp: stamp) else { continue }
            if let o = offered[f], o.stamp == stamp, now >= o.at, now.timeIntervalSince(o.at) < Self.offerGap { continue }
            guard let since = conditionsSince[f], now.timeIntervalSince(since) >= Self.settleSeconds else { continue }
            offered[f] = Offer(at: now, stamp: stamp)
            return f
        }
        return nil
    }

    /// Where the battery may be for the limit check, with macOS's limit at `limit`.
    public static func batteryRange(limit: Int) -> ClosedRange<Int> { (limit - underLimit)...(limit + raiseBy - headroom) }

    /// What a check waits for before it can run.
    public enum Wait: Equatable, Sendable {
        case batteryReading, limitReading, charger, chargingToStop
        case batteryAtLeast(Int), batteryBetween(ClosedRange<Int>)
        /// macOS has no limit set, and the form of the check that sets one isn't approved.
        case noLimitSet
        /// The no-limit form's own condition.
        case batteryChargingAtLeast(Int)
        /// macOS's limit is too high to raise: it needs to be this or lower.
        case limitAbove(Int)

        /// For the check's row on Hardware & Safety.
        public var words: String {
            switch self {
            case .batteryReading: return "Waiting: a battery reading"
            case .limitReading: return "Waiting: a reading of macOS's charge limit"
            case .charger: return "Waiting: plug in the charger"
            case .chargingToStop: return "Waiting: the battery to stop charging"
            case .batteryAtLeast(let p): return "Waiting: the battery needs to be at \(p)% or more"
            case .batteryBetween(let r): return "Waiting: the battery needs to be between \(r.lowerBound)% and \(r.upperBound)%"
            case .noLimitSet: return "Waiting: Plateau can't check this yet on a Mac with no limit set"
            case .batteryChargingAtLeast(let p): return "Waiting: the battery needs to be at \(p)% or more and charging"
            case .limitAbove(let p): return "Waiting: macOS's limit needs to be \(p)% or lower"
            }
        }
    }

    /// What `f`'s check is waiting for, in words for its row; nil when its conditions are met now.
    public static func waiting(for f: SetupFeature, battery: BatterySnapshot?, macOSLimit: SystemChargeLimit?,
                               noLimitApproved: Bool = SetupFeature.noLimitFormApproved) -> String? {
        wait(for: f, battery: battery, macOSLimit: macOSLimit, noLimitApproved: noLimitApproved)?.words
    }

    /// What `f`'s check is waiting for; nil when its conditions are met now.
    public static func wait(for f: SetupFeature, battery: BatterySnapshot?, macOSLimit: SystemChargeLimit?,
                            noLimitApproved: Bool = SetupFeature.noLimitFormApproved) -> Wait? {
        switch f {
        case .powerMetrics, .powerMode:
            return nil
        case .adapterControl:
            guard let battery else { return .batteryReading }
            guard battery.isPluggedIn else { return .charger }
            guard battery.percent >= chargerCheckMinimumPercent else { return .batteryAtLeast(chargerCheckMinimumPercent) }
            return nil
        case .macOSChargeLimit:
            guard let battery else { return .batteryReading }
            guard let macOSLimit, !macOSLimit.isUnknown else { return .limitReading }
            if case .none = macOSLimit.reading {
                guard noLimitApproved else { return .noLimitSet }
                guard battery.isPluggedIn else { return .charger }
                guard battery.percent >= noLimitMinimumPercent, battery.amperageMA >= chargingMA else {
                    return .batteryChargingAtLeast(noLimitMinimumPercent)
                }
                return nil
            }
            guard let limit = macOSLimit.effectiveLimit else { return .limitReading }
            guard limit + raiseBy <= 100 else { return .limitAbove(100 - raiseBy) }
            guard battery.isPluggedIn else { return .charger }
            let range = batteryRange(limit: limit)
            guard range.contains(battery.percent) else { return .batteryBetween(range) }
            guard battery.amperageMA < chargingMA else { return .chargingToStop }
            return nil
        }
    }
}
