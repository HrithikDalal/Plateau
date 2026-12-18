import Foundation

/// The supervised check that Plateau's preference write really moves macOS's own Charge Limit,
/// free of signal and file plumbing so it can run against fakes.
///
/// Order of events:
///  1. Preconditions, nothing written: the preferences are reachable, no Plateau change is outstanding,
///     macOS's current limit can be read (`pmset -g battlimit`) and lives in the two preference keys,
///     the charger is connected, the battery isn't charging, sits at or above macOS's limit and at least
///     `headroom` points below the target (80–85% for an 80% limit), and the gauge reports when it refreshed.
///  2. Target = the current limit + `raiseBy` (90% for an 80% limit). The gap is wide on purpose: macOS
///     reportedly resumes charging only about 5 points below its limit.
///  3. Record the original values on disk, write the target, read the preferences back.
///  4. Watch `battlimit` for up to `settleSeconds` until macOS reports the target.
///  5. Watch the battery for up to `chargeWaitSeconds` until a fresh gauge refresh (read twice, as in the
///     charger check) shows it charging.
///  6. Restore the recorded values exactly, read them back, and watch `battlimit` for the original limit.
///  7. Watch the battery again until a fresh refresh shows it no longer charging.
///
/// Every reading in steps 5 and 7 must have the charger connected; one that doesn't ends that step as
/// INCONCLUSIVE (the restore in step 6 still runs).
///
/// PASS needs all of it: macOS reported the target, the battery started charging, macOS reported the
/// original again and the charging stopped. A value read back alone proves nothing about what macOS does
/// with it, so a reported limit without the charging response is INCONCLUSIVE. Writing 100% (Top Up) is
/// not covered.
struct MacOSLimitVerification {
    struct Environment {
        var controller: SMCController
        var readLimit: () -> SystemChargeLimit
        var wait: (TimeInterval) -> Void
        var stop: StopRequest
        var log: (String) -> Void
        /// The SMC's `CHLT` bytes as hex, for the log only (it seems to mirror macOS's limit; unverified).
        var readCHLT: () -> String? = { nil }
        /// The battery, for the charging response. nil: unreadable.
        var readBattery: () -> BatterySnapshot? = { nil }
        /// Seconds since 1970, the clock the gauge's refresh time uses.
        var now: () -> TimeInterval = { Date().timeIntervalSince1970 }
        /// Called once the preferences are back as recorded (or nothing was written), so a held sleep can go ahead.
        var onRestored: () -> Void = {}
    }

    enum Outcome: Equatable {
        case refused(String)
        case pass
        case inconclusive(String)
        case interrupted(String)
        case restoreFailed(String)
    }

    struct Report {
        var outcome: Outcome
        var target: Int?
        var exitCode: Int32 {
            switch outcome {
            case .pass: return 0
            case .refused: return 1
            case .inconclusive: return 2
            case .restoreFailed: return 3
            case .interrupted: return 130
            }
        }
    }

    static let settleSeconds: TimeInterval = 30
    static let pollSeconds: TimeInterval = 2
    /// How far above the current limit the check sets macOS's.
    static let raiseBy = 10
    /// The battery must be at least this many points below the target, so charging is expected to start.
    static let headroom = 5
    /// How long to wait for each charging response: about four gauge refreshes.
    static let chargeWaitSeconds = 240
    /// At least this many mA into the battery counts as charging; at most `notChargingMA` as not charging.
    static let chargingMA = 100
    static let notChargingMA = 50

    let env: Environment

    func run() -> Report {
        let ctl = env.controller
        guard let prefs = ctl.macOSLimit else { return Report(outcome: .refused("macOS's charge-limit preferences aren't reachable")) }
        guard !ctl.hasOutstandingChanges else {
            return Report(outcome: .refused("Plateau has an outstanding change on record. Run --reset first"))
        }
        let before = env.readLimit()
        if case .unknown(let why) = before.reading { return Report(outcome: .refused("can't read macOS's current limit (\(why))")) }
        let original = prefs.read()
        let beforeLimit = before.effectiveLimit
        let target = (beforeLimit ?? 100) + Self.raiseBy
        env.log("macOS reports: \(before.summary) \(Self.describe(before))")
        env.log("preferences now: MCLFeatureState \(original.featureState.map(String.init) ?? "absent"), mclLimitValue \(original.limit.map(String.init) ?? "absent")")
        env.log("CHLT before: \(env.readCHLT() ?? "unreadable")")
        // Restoring "exactly" only restores macOS's limit if these two keys are where that limit lives.
        // If they don't match what macOS reports, the limit comes from somewhere else: stop here.
        guard original.featureState == 1, let beforeLimit, original.limit == beforeLimit else {
            return Report(outcome: .refused("the preferences don't hold the limit macOS reports (\(beforeLimit.map { "\($0)%" } ?? "no limit")), so restoring them might not restore it. The values above are the finding"))
        }
        guard target <= 100 else {
            return Report(outcome: .refused("macOS's limit is \(beforeLimit)%; the check needs it at \(100 - Self.raiseBy)% or below so it can raise it by \(Self.raiseBy)"))
        }
        guard let battery = env.readBattery() else { return Report(outcome: .refused("battery unreadable")) }
        env.log("battery: \(battery.percent)%, plugged=\(battery.isPluggedIn ? "yes" : "no"), current \(battery.amperageMA) mA")
        guard battery.isPluggedIn else { return Report(outcome: .refused("plug in the charger first")) }
        guard battery.gaugeUpdatedAt != nil else {
            return Report(outcome: .refused("the battery gauge doesn't report when it last refreshed, so fresh readings couldn't be told from old ones"))
        }
        guard battery.percent >= beforeLimit else {
            return Report(outcome: .refused("battery at \(battery.percent)%: it needs to be at macOS's limit (\(beforeLimit)%) or above, so charging is expected to stop again once the limit is restored"))
        }
        guard battery.percent <= target - Self.headroom else {
            return Report(outcome: .refused("battery at \(battery.percent)%: it needs to be at \(target - Self.headroom)% or below so charging is expected to start at a \(target)% limit"))
        }
        guard battery.amperageMA < Self.chargingMA else {
            return Report(outcome: .refused("the battery is already charging (\(battery.amperageMA) mA), so the check couldn't tell a response apart"))
        }
        if let why = env.stop.reason { return Report(outcome: .refused("stopped before anything was written (\(why))")) }

        env.log("setting macOS's Charge Limit to \(target)% …")
        var outcome: Outcome
        do {
            try ctl.setMacOSLimit(target, verifying: true)
            env.log("preferences read back: state 1, limit \(target)")
            switch watch(until: target) {
            case .seen(let after):
                env.log("macOS now reports \(target)% (after about \(Int(after)) s)")
                env.log("CHLT at \(target)%: \(env.readCHLT() ?? "unreadable")")
                env.log("waiting for the battery to start charging (up to \(Self.chargeWaitSeconds) s) …")
                switch observe("raised", until: { $0 >= Self.chargingMA }) {
                case .seen(let ma):
                    outcome = .pass
                    env.log("charging: \(ma) mA on a fresh gauge reading")
                case .notSeen(let last):
                    outcome = .inconclusive("macOS reported \(target)%, but the battery didn't start charging within \(Self.chargeWaitSeconds) s (\(Self.describeLast(last)))")
                case .unplugged: outcome = .inconclusive(Self.unpluggedNote)
                case .stopped(let why): outcome = .interrupted(why)
                }
            case .notSeen(let last): outcome = .inconclusive("macOS still reports \(last.map { "\($0)%" } ?? "no limit") after \(Int(Self.settleSeconds)) s")
            case .stopped(let why): outcome = .interrupted(why)
            }
        } catch {
            outcome = .inconclusive("the write wasn't confirmed: \(error)")
        }

        guard ctl.macOSLimitChanged else {
            env.log("nothing was written, so there is nothing to restore")
            env.onRestored()
            return Report(outcome: outcome, target: target)
        }
        env.log("restoring the original values …")
        guard ctl.restoreMacOSLimit(force: true) == .restored else {
            env.log("RESTORE FAILED: the preferences didn't read back as recorded. Run --reset now; see docs/SAFETY.md §4.")
            return Report(outcome: .restoreFailed("preferences not restored"), target: target)
        }
        env.log("preferences restored and read back")
        env.onRestored()
        // Watch for the original limit even after a stop: the restore is done, this only confirms it.
        switch watch(until: beforeLimit, ignoringStop: true) {
        case .seen:
            env.log("macOS reports \(beforeLimit)% again")
            env.log("CHLT after: \(env.readCHLT() ?? "unreadable")")
        case .notSeen(let last):
            env.log("The preferences are back as recorded, but macOS reports \(last.map { "\($0)%" } ?? "no limit"), not the original \(beforeLimit)%.")
            env.log("Set it in System Settings → Battery. (--reset won't help: the record is already cleared.) If something snaps it back, the other app's helper may be running.")
            return Report(outcome: .restoreFailed("macOS didn't return to the original limit"), target: target)
        case .stopped: break
        }
        // The charging must stop again under the original limit.
        if outcome == .pass {
            env.log("waiting for the charging to stop (up to \(Self.chargeWaitSeconds) s) …")
            switch observe("restored", until: { $0 <= Self.notChargingMA }) {
            case .seen(let ma): env.log("not charging: \(ma) mA on a fresh gauge reading")
            case .notSeen(let last):
                outcome = .inconclusive("the original limit is back, but the battery was still charging \(Self.chargeWaitSeconds) s later (\(Self.describeLast(last)))")
            case .unplugged: outcome = .inconclusive(Self.unpluggedNote)
            case .stopped(let why): outcome = .interrupted(why)
            }
        }
        return Report(outcome: outcome, target: target)
    }

    /// `unplugged`: a reading in the phase had the charger disconnected. A drain then reads as "not
    /// charging", and an unplug and replug within one gauge refresh can leave the deciding reading
    /// looking normal, so any such reading ends the phase.
    private enum Response { case seen(Int), notSeen(Int?), unplugged, stopped(String) }

    static let unpluggedNote = "the charger was unplugged during the check, so the battery's current says nothing about macOS's limit"

    static func describeLast(_ ma: Int?) -> String { ma.map { "last fresh reading \($0) mA" } ?? "no fresh gauge reading" }

    /// Reads the battery once a second until a settled fresh gauge refresh (see
    /// `AdapterVerification.settledFresh`) has a current that `matches`, the time runs out, or a stop
    /// arrives. Only refreshes at least 10 s after this phase began count, so an old current can't decide it.
    private func observe(_ phase: String, until matches: (Int) -> Bool) -> Response {
        let began = env.now()
        var samples: [AdapterVerification.Sample] = []
        for _ in 0..<Self.chargeWaitSeconds {
            if let why = env.stop.reason { return .stopped(why) }
            if let b = env.readBattery() {
                let at = env.now()
                samples.append(AdapterVerification.Sample(phase: phase, snapshot: b, inputW: nil, at: at))
                let age = b.gaugeUpdatedAt.map { "\(max(0, Int(at) - $0)) s old" } ?? "age unknown"
                let fresh = AdapterVerification.isFresh(b, since: began) ? "  fresh" : ""
                env.log("  \(phase) plugged=\(b.isPluggedIn ? "yes" : "no ") current=\(b.amperageMA) mA (gauge \(age))  \(b.percent)%\(fresh)")
                if !b.isPluggedIn { return .unplugged }
                if let hit = AdapterVerification.settledFresh(samples, since: began).first(where: { matches($0.snapshot.amperageMA) }) {
                    return .seen(hit.snapshot.amperageMA)
                }
            }
            env.wait(1)
        }
        return .notSeen(AdapterVerification.settledFresh(samples, since: began).last?.snapshot.amperageMA)
    }

    /// Every entry `battlimit` lists, so a run where only one of several entries moves can be explained.
    static func describe(_ l: SystemChargeLimit) -> String {
        switch l.reading {
        case .none: return "[no limits]"
        case .unknown(let why): return "[unreadable: \(why)]"
        case .limits(let entries):
            return "[" + entries.map { e in
                "\(e.soc.map { "\($0)%" } ?? "?") \(e.reason ?? "?")\(e.terminated == true ? " terminated" : "")"
            }.joined(separator: ", ") + "]"
        }
    }

    private enum Watch { case seen(TimeInterval), notSeen(Int?), stopped(String) }

    /// Polls `battlimit` until it reports `limit` (nil: no limit), the time runs out, or a stop arrives.
    private func watch(until limit: Int?, ignoringStop: Bool = false) -> Watch {
        var waited: TimeInterval = 0
        var last: Int?
        while true {
            let now = env.readLimit()
            last = now.effectiveLimit
            env.log("  +\(Int(waited)) s: \(Self.describe(now))")
            if !now.isUnknown, last == limit { return .seen(waited) }
            if waited >= Self.settleSeconds { return .notSeen(last) }
            if !ignoringStop, let why = env.stop.reason { return .stopped(why) }
            env.wait(Self.pollSeconds)
            waited += Self.pollSeconds
        }
    }
}
