import Foundation

/// Decides which setup check the app asks the helper for next, on its own, while Plateau runs
/// (docs/superpowers/specs/2026-12-22-one-password-setup-design.md): one at a time, in the order
/// power samples, Energy Mode, charger, macOS's limit, and only once that check's conditions have held
/// for `settleSeconds`, so a check never starts on a passing moment.
///
/// A feature is checked when it has no result, its pass no longer counts (macOS updated, or the check's
/// version went up), it was refused (a condition wasn't met) or stopped by something other than the
/// person. A failure, a switch-off by the person, or a restore still being followed is left alone. An
/// offer isn't repeated for the same feature within `offerGap` on the same macOS build: the helper
/// allows one start per feature per hour.
public struct SetupScheduler: Sendable {
    public static let order: [SetupFeature] = [.powerMetrics, .powerMode, .adapterControl, .macOSChargeLimit]
    public static let settleSeconds: TimeInterval = 120
    /// A minute over the helper's hour (`SetupCheckRunner.startGap`). The helper times its hour from when
    /// a request reaches it, a moment after the tick that made the offer; ticks divide the hour, so an
    /// offer at exactly the hour could arrive a millisecond early, be refused, and wait another hour.
    public static let offerGap: TimeInterval = 3600 + 60
    /// The charger check's floor (`AdapterVerification.minimumPercent` in the helper).
    public static let chargerCheckMinimumPercent = 30
    /// The limit-on form raises macOS's limit by this much and needs the battery at most `underLimit`
    /// points under the limit (macOS holds it there without charging) and at most `headroom` above it
    /// (`MacOSLimitVerification.raiseBy`/`underLimit`/`headroom` in the helper).
    public static let raiseBy = 10, underLimit = 3, headroom = 5
    /// The no-limit form (`MacOSLimitVerification.noLimitMinimumPercent`, `chargingMA`).
    public static let noLimitMinimumPercent = 85, chargingMA = 100

    private struct Offer: Sendable { var at: Date; var stamp: String }
    private var conditionsSince: [SetupFeature: Date] = [:]
    private var offered: [SetupFeature: Offer] = [:]
    /// Whether the no-limit form of the limit check may be offered (plan Task 15 approves it).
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
    /// feature's conditions have held.
    public mutating func next(status: SetupStatus, battery: BatterySnapshot?, macOSLimit: SystemChargeLimit?,
                              busy: Bool, stamp: String, now: Date) -> SetupFeature? {
        for f in Self.order {
            if Self.waiting(for: f, battery: battery, macOSLimit: macOSLimit, noLimitApproved: noLimitApproved) == nil {
                if conditionsSince[f] == nil || now < conditionsSince[f]! { conditionsSince[f] = now }
            } else {
                conditionsSince[f] = nil
            }
        }
        guard !busy, status.running == nil else { return nil }
        for f in Self.order {
            guard let state = status.state(f), state.consented, Self.needsCheck(state.record, stamp: stamp) else { continue }
            if let o = offered[f], o.stamp == stamp, now >= o.at, now.timeIntervalSince(o.at) < Self.offerGap { continue }
            guard let since = conditionsSince[f], now.timeIntervalSince(since) >= Self.settleSeconds else { continue }
            offered[f] = Offer(at: now, stamp: stamp)
            return f
        }
        return nil
    }

    /// What `f`'s check is waiting for, in words for its row; nil when its conditions are met now.
    public static func waiting(for f: SetupFeature, battery: BatterySnapshot?, macOSLimit: SystemChargeLimit?,
                               noLimitApproved: Bool = SetupFeature.noLimitFormApproved) -> String? {
        switch f {
        case .powerMetrics, .powerMode:
            return nil
        case .adapterControl:
            guard let battery else { return "Waiting: a battery reading" }
            guard battery.isPluggedIn else { return "Waiting: plug in the charger" }
            guard battery.percent >= chargerCheckMinimumPercent else {
                return "Waiting: the battery needs to be at \(chargerCheckMinimumPercent)% or more"
            }
            return nil
        case .macOSChargeLimit:
            guard let battery else { return "Waiting: a battery reading" }
            guard let macOSLimit, !macOSLimit.isUnknown else { return "Waiting: a reading of macOS's charge limit" }
            if case .none = macOSLimit.reading {
                guard noLimitApproved else { return "Waiting: Plateau can't check this yet on a Mac with no limit set" }
                guard battery.isPluggedIn else { return "Waiting: plug in the charger" }
                guard battery.percent >= noLimitMinimumPercent, battery.amperageMA >= chargingMA else {
                    return "Waiting: the battery needs to be at \(noLimitMinimumPercent)% or more and charging"
                }
                return nil
            }
            guard let limit = macOSLimit.effectiveLimit else { return "Waiting: a reading of macOS's charge limit" }
            guard limit + raiseBy <= 100 else { return "Waiting: macOS's limit needs to be \(100 - raiseBy)% or lower" }
            guard battery.isPluggedIn else { return "Waiting: plug in the charger" }
            guard ((limit - underLimit)...(limit + headroom)).contains(battery.percent) else {
                return "Waiting: the battery needs to be between \(limit - underLimit)% and \(limit + headroom)%"
            }
            guard battery.amperageMA < chargingMA else { return "Waiting: the battery to stop charging" }
            return nil
        }
    }
}
