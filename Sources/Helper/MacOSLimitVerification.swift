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
///     While the battery charges, macOS takes a lower limit only at the battery's next percent change
///     (or once charging stops): seen on this Mac on 2026-12-18 (about 4 minutes), and described in
///     `batt`'s pkg/powerui. So this watch lasts until one of those happens plus `restoreGraceSeconds`,
///     capped at `restoreCapSeconds`.
///  7. Watch the battery again until a fresh refresh shows it no longer charging.
///
/// Every reading in steps 5 and 7 must have the charger connected; one that doesn't ends that step as
/// INCONCLUSIVE (the restore in step 6 still runs).
///
/// PASS needs all of it: macOS reported the target, the battery started charging, macOS reported the
/// original again and the charging stopped. A value read back alone proves nothing about what macOS does
/// with it, so a reported limit without the charging response is INCONCLUSIVE. Writing 100% (Top up) is
/// not covered.
///
/// Exit codes: 0 PASS, 1 not run, 2 INCONCLUSIVE, 3 the preferences couldn't be restored (run --reset),
/// 4 restored but macOS didn't take it (set it in System Settings; --reset won't help), 5 restored but
/// not yet confirmed (macOS should take it at the next percent; check --macos-limit), 130 stopped.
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
        /// The preferences couldn't be put back: `--reset` can still do it.
        case restoreFailed(String)
        /// The preferences are back, but macOS kept the raised limit after the moment it should have
        /// taken the original. `--reset` can't help (its record is cleared): System Settings can.
        case restoreNotApplied(String)
        /// The preferences are back and macOS hadn't taken them yet when the watch ended for a reason
        /// that doesn't show a fault (the cap, an unplug). It should follow at the next percent change.
        case restoreUnconfirmed(String)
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
            case .restoreNotApplied: return 4
            case .restoreUnconfirmed: return 5
            case .interrupted: return 130
            }
        }
    }

    /// How long macOS gets to report the raised limit (it took 0 s on this Mac, battery not charging).
    static let settleSeconds: TimeInterval = 30
    /// After the battery's percent changes or charging stops, how long macOS gets to report the original.
    static let restoreGraceSeconds: TimeInterval = 60
    /// The longest the restore watch lasts with neither of those happening.
    static let restoreCapSeconds: TimeInterval = 600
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
        guard ctl.outstandingChanges(ignoringMacOSLimit: true).isEmpty else {
            return Report(outcome: .refused("Plateau has an outstanding change on record. Run --reset first"))
        }
        // A limit Plateau holds for the person (call 1): the check starts from it, puts exactly it back,
        // and leaves the person's own original on record.
        let hold = ctl.macOSLimitHold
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

        let changed = hold.map { ctl.macOSLimitHold != $0 || prefs.read() != original } ?? ctl.macOSLimitChanged
        guard changed else {
            env.log("nothing was written, so there is nothing to restore")
            env.onRestored()
            return Report(outcome: outcome, target: target)
        }
        env.log("restoring the original values …")
        let restored = hold.map { ctl.putBackMacOSLimit(original, keeping: $0) } ?? ctl.restoreMacOSLimit(force: true)
        guard restored == .restored else {
            env.log("RESTORE FAILED: the preferences didn't read back as recorded. Run --reset now; see docs/SAFETY.md §4.")
            return Report(outcome: .restoreFailed("preferences not restored"), target: target)
        }
        env.log("preferences restored and read back")
        env.onRestored()
        env.log("waiting for macOS to report \(beforeLimit)% again (while charging it takes a lower limit at the battery's next percent; up to \(Int(Self.restoreCapSeconds)) s) …")
        func shown(_ l: Int?) -> String { l.map { "\($0)%" } ?? "no limit" }
        switch watchRestore(until: beforeLimit) {
        case .seen(let after, let trigger):
            env.log("macOS reports \(beforeLimit)% again (after about \(Int(after)) s\(trigger.map { "; \($0)" } ?? ""))")
            env.log("CHLT after: \(env.readCHLT() ?? "unreadable")")
        case .notApplied(let last, let trigger):
            env.log("The preferences are back as recorded, but macOS still reports \(shown(last)), not the original \(beforeLimit)%, \(Int(Self.restoreGraceSeconds)) s after \(trigger).")
            env.log("Set it in System Settings → Battery. --reset won't help: the preferences already hold the original and the record is cleared.")
            return Report(outcome: .restoreNotApplied("macOS still reports \(shown(last)) after \(trigger)"), target: target)
        case .unconfirmed(let last, let why):
            env.log("The preferences are back as recorded (\(beforeLimit)%); macOS still reported \(shown(last)) when the watch ended (\(why)).")
            env.log("macOS should take it at the battery's next percent change. Check with --macos-limit; if it still shows \(shown(last)) after that, set it in System Settings → Battery.")
            return Report(outcome: .restoreUnconfirmed("\(why); macOS still reported \(shown(last))"), target: target)
        case .stopped(let why, let last):
            env.log("Stopped while waiting: the preferences hold \(beforeLimit)% again; macOS last reported \(shown(last)). It should take \(beforeLimit)% at the battery's next percent change; check with --macos-limit.")
            return Report(outcome: .interrupted(why), target: target)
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

    private enum RestoreWatch {
        /// Seen after this many seconds; the second value says what came first, if anything did.
        case seen(TimeInterval, String?)
        /// Not seen within the grace after this trigger ("the battery went from 80% to 81%").
        case notApplied(Int?, String)
        /// Not seen, with no sign of a fault: the cap ran out or the charger was unplugged.
        case unconfirmed(Int?, String)
        case stopped(String, Int?)
    }

    /// Polls `battlimit` and the battery until macOS reports `limit`. Ends `notApplied` once
    /// `restoreGraceSeconds` have passed since the battery's percent changed or charging stopped (or
    /// since the start, if it wasn't charging), `unconfirmed` at the cap or on an unplugged reading, and
    /// `stopped` on a stop: the preferences are already restored, so a stop needn't wait.
    /// Logs only when something changes, plus once a minute.
    private func watchRestore(until limit: Int) -> RestoreWatch {
        var waited: TimeInterval = 0
        let first = env.readBattery()
        let basePercent = first?.percent
        var trigger: (at: TimeInterval, what: String)?
        if let first, first.amperageMA <= Self.notChargingMA {
            trigger = (0, "the restore, with the battery not charging (\(first.amperageMA) mA)")
        }
        var lastLine = ""
        var lastLogAt: TimeInterval = -60
        while true {
            let reading = env.readLimit()
            let last = reading.effectiveLimit
            let b = env.readBattery()
            let line = Self.describe(reading) + (b.map { "  battery \($0.percent)% \($0.amperageMA) mA plugged=\($0.isPluggedIn ? "yes" : "no")" } ?? "  battery unreadable")
            if line != lastLine || waited - lastLogAt >= 60 {
                env.log("  +\(Int(waited)) s: \(line)")
                lastLine = line
                lastLogAt = waited
            }
            if !reading.isUnknown, last == limit { return .seen(waited, trigger.flatMap { $0.at > 0 ? $0.what : nil }) }
            if let b, !b.isPluggedIn { return .unconfirmed(last, "the charger was unplugged") }
            if trigger == nil, let b {
                if let p = basePercent, b.percent != p {
                    trigger = (waited, "the battery went from \(p)% to \(b.percent)%")
                } else if b.amperageMA <= Self.notChargingMA {
                    trigger = (waited, "charging stopped (\(b.amperageMA) mA)")
                }
                if let t = trigger { env.log("  +\(Int(waited)) s: \(t.what)") }
            }
            if let t = trigger, waited - t.at >= Self.restoreGraceSeconds { return .notApplied(last, t.what) }
            if waited >= Self.restoreCapSeconds {
                return .unconfirmed(last, "\(Int(Self.restoreCapSeconds)) s passed without the battery's percent changing")
            }
            if let why = env.stop.reason { return .stopped(why, last) }
            env.wait(Self.pollSeconds)
            waited += Self.pollSeconds
        }
    }

    private enum Watch { case seen(TimeInterval), notSeen(Int?), stopped(String) }

    /// Polls `battlimit` until it reports `limit` (nil: no limit), the time runs out, or a stop arrives.
    private func watch(until limit: Int?) -> Watch {
        var waited: TimeInterval = 0
        var last: Int?
        while true {
            let now = env.readLimit()
            last = now.effectiveLimit
            env.log("  +\(Int(waited)) s: \(Self.describe(now))")
            if !now.isUnknown, last == limit { return .seen(waited) }
            if waited >= Self.settleSeconds { return .notSeen(last) }
            if let why = env.stop.reason { return .stopped(why) }
            env.wait(Self.pollSeconds)
            waited += Self.pollSeconds
        }
    }
}
