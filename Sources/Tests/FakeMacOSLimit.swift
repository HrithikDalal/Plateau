import Foundation

/// macOS's charge-limit preferences in memory. `powerAgentFollows` makes `battlimit` (via `limitReading`)
/// track the preferences after a notification, as macOS's power agent is expected to.
final class FakeMacOSLimit: MacOSLimitAccess {
    var values: MCLValues
    var writes: [MCLValues] = []
    var notifications = 0
    var failWrites = false
    /// After the next write, every later write fails (an undo that can't happen).
    var failWritesAfterNext = false
    /// The next write "succeeds" but stores this instead (as if macOS rewrote it on save).
    var rewriteNextWrite: MCLValues?
    /// What `pmset -g battlimit` would show; follows the preferences on notify when `powerAgentFollows`.
    var reported: Int?
    var powerAgentFollows = true
    var beforeWrite: (() -> Void)?
    /// What this Mac did on 2026-12-18: a target posted while this returns true (the battery charging)
    /// waits until `registerPending()`, called at the battery's next percent change or when charging stops.
    var defersWhile: (() -> Bool)?
    /// The waiting target is never taken (a macOS that ignores it).
    var dropsPending = false
    private(set) var pendingReport: Int??
    func registerPending() {
        guard let p = pendingReport else { return }
        pendingReport = nil
        if !dropsPending { reported = p }
    }

    init(state: Int? = 1, limit: Int? = 80) {
        values = MCLValues(featureState: state, limit: limit)
        reported = state == 1 ? limit : nil
    }

    func read() -> MCLValues { values }
    func write(_ v: MCLValues) throws {
        beforeWrite?()
        if failWrites { throw MacOSLimitError.notSaved }
        writes.append(v)
        values = rewriteNextWrite ?? v
        rewriteNextWrite = nil
        if failWritesAfterNext { failWritesAfterNext = false; failWrites = true }
    }
    func notifyChanged() {
        notifications += 1
        guard powerAgentFollows else { return }
        let v = values.featureState == 1 ? values.limit : nil
        if let d = defersWhile, d() { pendingReport = .some(v) } else { reported = v; pendingReport = nil }
    }

    /// Like this Mac at its worst: on battery `pmset -g battlimit` can report no limit although one is set.
    var onCharger: (() -> Bool)?
    var limitReading: SystemChargeLimit {
        if let onCharger, !onCharger() { return SystemChargeLimit(.none) }
        guard let reported else { return SystemChargeLimit(.none) }
        return SystemChargeLimit(.limits([.init(soc: reported, reason: "manualChargeLimit", terminated: false, drain: true)]))
    }
}

/// A battery whose charging follows the limit macOS reports, seen through a gauge that refreshes every
/// `period` seconds (so the current it reports can be up to a minute old, as on the real Mac).
final class FakeLimitBattery {
    let prefs: FakeMacOSLimit
    var clock: TimeInterval = 1_800_000_000
    var period: TimeInterval = 60
    var percent = 80
    var plugged = true
    /// Starts charging once the battery is this many points below macOS's limit.
    var resumeBelow = 5
    var respondsToLimit = true
    var keepsCharging = false
    var gaugeReportsTime = true
    var charging = false
    var gaugeTime: TimeInterval
    /// Seconds of charging per percent point; nil: the percent never changes.
    var secondsPerPercent: TimeInterval?
    private var chargedFor: TimeInterval = 0
    var gaugeAmp = 0
    /// A busy Mac: the current the gauge shows instead at this time, or nil for the usual one.
    var load: ((TimeInterval) -> Int?)?
    /// The charger's input in watts; nil: this Mac has no such reading.
    var inputW: Double? = 60

    init(_ prefs: FakeMacOSLimit) {
        self.prefs = prefs
        gaugeTime = clock - 30
    }

    func refresh() {
        let wasCharging = charging
        if charging, plugged, let step = secondsPerPercent {
            chargedFor += period
            if chargedFor >= step { chargedFor = 0; percent += 1; prefs.registerPending() }
        }
        let limit = prefs.reported ?? 100
        if respondsToLimit, plugged, percent <= limit - resumeBelow { charging = true }
        if !keepsCharging, percent >= limit { charging = false }
        if wasCharging, !charging { prefs.registerPending() }
    }

    /// The battery and power agent as seen on this Mac: a lower limit posted while charging is taken
    /// at the next percent, about 4 minutes in.
    static func likeThisMac(_ prefs: FakeMacOSLimit, secondsPerPercent: TimeInterval? = 240) -> FakeLimitBattery {
        let b = FakeLimitBattery(prefs)
        b.secondsPerPercent = secondsPerPercent
        prefs.defersWhile = { [weak b] in b?.charging ?? false }
        return b
    }

    func reading() -> BatterySnapshot {
        while clock >= gaugeTime + period {
            gaugeTime += period
            refresh()
            gaugeAmp = plugged ? (load?(gaugeTime) ?? (charging ? 1_500 : 0)) : -800
        }
        return BatterySnapshot(percent: percent, isPluggedIn: plugged, isCharging: charging,
                               amperageMA: gaugeAmp, gaugeUpdatedAt: gaugeReportsTime ? Int(gaugeTime) : nil)
    }
}
