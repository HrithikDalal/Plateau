import Foundation

/// The supervised check that Plateau's preference write really moves macOS's own Charge Limit,
/// free of signal and file plumbing so it can run against fakes.
///
/// Order of events:
///  1. Preconditions, nothing written: the preferences are reachable, no Plateau change is outstanding,
///     macOS's current limit can be read (`pmset -g battlimit`) and lives in the two preference keys,
///     the charger is connected, the battery isn't charging, sits at most `underLimit` points under macOS's
///     limit (macOS holds it there without charging) and at least `headroom` points below the target
///     (77–85% for an 80% limit), and the gauge reports when it refreshed.
///  2. Target = the current limit + `raiseBy` (90% for an 80% limit). The gap is wide on purpose: macOS
///     reportedly resumes charging only about 5 points below its limit.
///  3. Record the original values on disk, write the target, read the preferences back.
///  4. Watch `battlimit` for up to `settleSeconds` until macOS reports the target. The no-limit form sets
///     a lower limit on a charging battery, which macOS takes only at the next percent, so it watches as
///     step 6 does.
///  5. Watch the battery for up to `chargeWaitSeconds` until a fresh gauge refresh (read twice, as in the
///     charger check) shows it charging.
///  6. Restore the recorded values exactly, read them back, and watch `battlimit` for the original limit.
///     While the battery charges, macOS takes a lower limit only at the battery's next percent change
///     (or once charging stops), which can take minutes. So this watch lasts until one of those happens plus `restoreGraceSeconds`,
///     capped at `restoreCapSeconds`.
///  7. Watch the battery again until a fresh refresh shows it no longer charging: up to `chargeWaitSeconds`,
///     plus `secondsPerPointUnder` for each point the battery started under the limit.
///
/// A busy Mac can use more than the charger gives, and the battery then makes up the difference: its current is
/// negative though nobody stopped the charging. That's told apart by the charger's input (`isAssisting`) and
/// decides nothing: step 6 goes on waiting, and a step 5 or 7 that sees nothing else ends the check as cut
/// short, to run again later, not as failed (seen on this Mac on 2026-12-28).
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
        /// The charger's live input in watts (the SMC's reading), to tell a Mac that uses more than the
        /// charger gives from one macOS runs on its battery. nil: no such reading.
        var inputPower: () -> Double? = { nil }
        /// Seconds since 1970, the clock the gauge's refresh time uses.
        var now: () -> TimeInterval = { Date().timeIntervalSince1970 }
        /// Called once the preferences are back as recorded (or nothing was written), so a held sleep can go ahead.
        var onRestored: () -> Void = {}
        /// Whether the no-limit form may run when macOS reports no limit (the CLI: yes; the helper's
        /// setup checks: only once `SetupFeature.noLimitFormApproved`).
        var allowNoLimit: Bool = true
    }

    /// Which check runs, picked from what macOS reports at the start: a limit on (raise it by
    /// `raiseBy`, expect charging to start, put it back, expect it to stop) or none (set
    /// `noLimitTarget`, expect charging to stop, remove it, expect charging to start again).
    enum Form: String, Sendable { case limitOn, noLimit }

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
        var form: Form?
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
    /// The same for the no-limit form, both ways: `batt` and Ampere report macOS taking up to 82 s.
    static let noLimitGraceSeconds: TimeInterval = 90
    /// The longest the restore watch lasts with neither of those happening.
    static let restoreCapSeconds: TimeInterval = 600
    static let pollSeconds: TimeInterval = 2
    /// How far above the current limit the check sets macOS's.
    static let raiseBy = 10
    /// The no-limit form sets this limit, and needs the battery at `noLimitMinimumPercent` or above.
    static let noLimitTarget = 80
    static let noLimitMinimumPercent = 85
    /// The battery must be at least this many points below the target, so charging is expected to start.
    static let headroom = 5
    /// How far under macOS's limit the battery may start: macOS holds it a point or two under without
    /// charging. From there it charges on up to the limit after the restore, so the wait for that
    /// charging to stop grows by `secondsPerPointUnder` for each point it started under.
    static let underLimit = 3
    /// About twice the 85 s a point this Mac took at 3.7 A on 2026-12-21.
    static let secondsPerPointUnder = 180
    /// How long to wait for each charging response: about four gauge refreshes.
    static let chargeWaitSeconds = 240
    /// At least this many mA into the battery counts as charging; at most `notChargingMA` as not charging.
    static let chargingMA = 100
    static let notChargingMA = 50

    /// The battery is helping the charger power a busy Mac: current out of it while the charger delivers.
    /// (Where macOS runs the Mac on its battery to come down to a limit, the charger's input is near 0.)
    static func isAssisting(_ mA: Int, inputW: Double?) -> Bool {
        mA < -notChargingMA && (inputW ?? 0) > AdapterVerification.inputOffWatts
    }

    /// Why charging has stopped, for the restore watch: at rest, or macOS running the Mac on the battery.
    /// Without a charger reading a negative current could be either, so it says nothing.
    private func chargingStopped(_ mA: Int) -> Bool { Self.chargingStopped(mA, inputW: env.inputPower) }

    static func chargingStopped(_ mA: Int, inputW: () -> Double?) -> Bool {
        if abs(mA) <= notChargingMA { return true }
        guard mA < 0, let input = inputW() else { return false }
        return input <= AdapterVerification.inputOffWatts
    }

    let env: Environment

    func run() -> Report {
        let ctl = env.controller
        guard let prefs = ctl.macOSLimit else { return Report(outcome: .refused("macOS's charge-limit preferences aren't reachable")) }
        guard ctl.outstandingChanges(ignoringMacOSLimit: true).isEmpty else {
            return Report(outcome: .refused("Plateau has an outstanding change on record. Run --reset first"))
        }
        // A limit Plateau holds for the person: the check starts from it, puts exactly it back,
        // and leaves the person's own original on record.
        let hold = ctl.macOSLimitHold
        let before = env.readLimit()
        if case .unknown(let why) = before.reading { return Report(outcome: .refused("can't read macOS's current limit (\(why))")) }
        let original = prefs.read()
        let beforeLimit = before.effectiveLimit
        let form: Form
        if case .none = before.reading { form = .noLimit } else { form = .limitOn }
        func refused(_ why: String) -> Report { Report(outcome: .refused(why), form: form) }
        let target = form == .noLimit ? Self.noLimitTarget : (beforeLimit ?? 100) + Self.raiseBy
        env.log("macOS reports: \(before.summary) \(Self.describe(before))")
        env.log("preferences now: MCLFeatureState \(original.featureState.map(String.init) ?? "absent"), mclLimitValue \(original.limit.map(String.init) ?? "absent")")
        env.log("CHLT before: \(env.readCHLT() ?? "unreadable")")
        switch form {
        case .limitOn:
            // Restoring "exactly" only restores macOS's limit if these two keys are where that limit lives.
            // If they don't match what macOS reports, the limit comes from somewhere else: stop here.
            guard original.featureState == 1, let beforeLimit, original.limit == beforeLimit else {
                return refused("the preferences don't hold the limit macOS reports (\(beforeLimit.map { "\($0)%" } ?? "no limit")), so restoring them might not restore it. The values above are the finding")
            }
            guard target <= 100 else {
                return refused("macOS's limit is \(beforeLimit)%; the check needs it at \(100 - Self.raiseBy)% or below so it can raise it by \(Self.raiseBy)")
            }
        case .noLimit:
            guard env.allowNoLimit else {
                return refused("macOS has no charge limit set; this check needs one at \(100 - Self.raiseBy)% or below (System Settings → Battery)")
            }
            guard original.featureState != 1 else {
                return refused("the preferences don't hold the limit macOS reports (no limit), so restoring them might not restore it. The values above are the finding")
            }
        }
        env.log("form: \(form == .noLimit ? "no limit on: set \(target)%, expect charging to stop, remove it, expect it back" : "limit on: raise to \(target)%, expect charging, put it back, expect it to stop")")
        guard let battery = env.readBattery() else { return refused("battery unreadable") }
        env.log("battery: \(battery.percent)%, plugged=\(battery.isPluggedIn ? "yes" : "no"), current \(battery.amperageMA) mA")
        guard battery.isPluggedIn else { return refused("plug in the charger first") }
        guard battery.gaugeUpdatedAt != nil else {
            return refused("the battery gauge doesn't report when it last refreshed, so fresh readings couldn't be told from old ones")
        }
        switch form {
        case .limitOn:
            guard let beforeLimit, battery.percent >= beforeLimit - Self.underLimit else {
                return refused("battery at \(battery.percent)%: it needs to be at \(beforeLimit.map { "\($0 - Self.underLimit)% or above (at most \(Self.underLimit) points under macOS's \($0)% limit)" } ?? "macOS's limit or above"), so charging is expected to stop again once the limit is restored")
            }
            guard battery.percent <= target - Self.headroom else {
                return refused("battery at \(battery.percent)%: it needs to be at \(target - Self.headroom)% or below so charging is expected to start at a \(target)% limit")
            }
            guard battery.amperageMA < Self.chargingMA else {
                return refused("the battery is already charging (\(battery.amperageMA) mA), so the check couldn't tell a response apart")
            }
        case .noLimit:
            guard battery.percent >= Self.noLimitMinimumPercent else {
                return refused("battery at \(battery.percent)%: it needs to be at \(Self.noLimitMinimumPercent)% or above so charging is expected to stop at a \(target)% limit")
            }
            guard battery.amperageMA >= Self.chargingMA else {
                return refused("the battery isn't charging (\(battery.amperageMA) mA), so the check couldn't tell a response apart")
            }
        }
        if let why = env.stop.reason { return refused("stopped before anything was written (\(why))") }
        // Started under the limit: after the restore the battery charges on up to it before stopping.
        let pointsUnder = form == .limitOn ? max(0, (beforeLimit ?? 0) - battery.percent) : 0
        let restoreWait = Self.chargeWaitSeconds + pointsUnder * Self.secondsPerPointUnder

        // What the response to the change and to the restore look like in each form.
        typealias Seen = (AdapterVerification.Sample) -> Bool
        let charges: (String, Seen) = ("raised", { $0.snapshot.amperageMA >= Self.chargingMA })
        let stops: (String, Seen) = ("restored", {
            $0.snapshot.amperageMA <= Self.notChargingMA && !Self.isAssisting($0.snapshot.amperageMA, inputW: $0.inputW)
        })
        let (changePhase, changeSeen) = form == .noLimit ? ("lowered", stops.1) : charges
        let (restorePhase, restoreSeen) = form == .noLimit ? ("restored", charges.1) : stops
        let changeWord = form == .noLimit ? "stop" : "start"
        let restoreWord = form == .noLimit ? "start again" : "stop"
        func shown(_ l: Int?) -> String { l.map { "\($0)%" } ?? "no limit" }

        // What the check found goes on record before anything is written, so a crash still restores it.
        do { try ctl.setCheckRestore(original) } catch {
            return refused("the check's restore couldn't be recorded (\(error)), so nothing was written")
        }
        env.log("setting macOS's Charge Limit to \(target)% …")
        var outcome: Outcome
        var written = false
        do {
            try ctl.setMacOSLimit(target, verifying: true)
            written = true
            env.log("preferences read back: state 1, limit \(target)")
            switch form == .noLimit ? watchLowered(to: target) : watch(until: target) {
            case .seen(let after):
                env.log("macOS now reports \(target)% (after about \(Int(after)) s)")
                env.log("CHLT at \(target)%: \(env.readCHLT() ?? "unreadable")")
                env.log("waiting for the battery to \(changeWord) charging (up to \(Self.chargeWaitSeconds) s) …")
                switch observe(changePhase, until: changeSeen) {
                case .seen(let ma):
                    outcome = .pass
                    env.log("\(form == .noLimit ? "not charging" : "charging"): \(ma) mA on a fresh gauge reading")
                case .notSeen(let last):
                    outcome = .inconclusive("macOS reported \(target)%, but the battery didn't \(changeWord) charging within \(Self.chargeWaitSeconds) s (\(Self.describeLast(last)))")
                case .busy: outcome = .interrupted(Self.busyNote)
                case .unplugged: outcome = .inconclusive(Self.unpluggedNote)
                case .stopped(let why): outcome = .interrupted(why)
                }
            case .notSeen(let last, let when): outcome = .inconclusive("macOS still reports \(shown(last)) \(when)")
            case .unplugged: outcome = .inconclusive(Self.unpluggedNote)
            case .stopped(let why): outcome = .interrupted(why)
            }
        } catch {
            outcome = .inconclusive("the write wasn't confirmed: \(error)")
        }
        func report(_ o: Outcome) -> Report { Report(outcome: o, target: target, form: form) }

        let changed = hold.map { ctl.macOSLimitHold != $0 || prefs.read() != original } ?? ctl.macOSLimitChanged
        guard changed else {
            env.log("nothing was written, so there is nothing to restore")
            try? ctl.setCheckRestore(nil)
            env.onRestored()
            return report(outcome)
        }
        // Neither the check's limit nor the original: a limit chosen elsewhere meanwhile. It wins over the
        // put-back, as it does at start-up and for --reset. An empty reading isn't a choice: that is put back.
        let now = prefs.read()
        if written, now.featureState != nil, ![original, MCLValues(featureState: 1, limit: target)].contains(now) {
            env.log("\(Self.changedElsewhereNote): left as it is")
            _ = ctl.restoreMacOSLimit()   // writes nothing over a newer choice; clears the record
            try? ctl.setCheckRestore(nil)
            env.onRestored()
            return report(Self.cutShort(outcome))
        }
        env.log("restoring the original values …")
        let restored = hold.map { ctl.putBackMacOSLimit(original, keeping: $0) } ?? ctl.restoreMacOSLimit(force: true)
        guard restored == .restored else {
            env.log("RESTORE FAILED: the preferences didn't read back as recorded. Run --reset now; see docs/SAFETY.md §4.")
            return report(.restoreFailed("preferences not restored"))
        }
        env.log("preferences restored and read back")
        /// From here on another value there is a newer choice, which says nothing about the check.
        func ended(_ o: Outcome) -> Report {
            report(o == .pass || prefs.read() == original ? o : Self.cutShort(o))
        }
        // The marker's job (start-up puts back what the check found) ends once the preferences hold it:
        // left open, it would re-write this limit at every later start, over any limit set since.
        try? ctl.setCheckRestore(nil)
        env.onRestored()
        env.log("waiting for macOS to report \(shown(beforeLimit)) again (while charging it takes a lower limit at the battery's next percent; up to \(Int(Self.restoreCapSeconds)) s) …")
        let grace = form == .noLimit ? Self.noLimitGraceSeconds : Self.restoreGraceSeconds
        switch watchTaken(beforeLimit, grace: grace, what: "the restore") {
        case .seen(let after, let trigger):
            env.log("macOS reports \(shown(beforeLimit)) again (after about \(Int(after)) s\(trigger.map { "; \($0)" } ?? ""))")
            env.log("CHLT after: \(env.readCHLT() ?? "unreadable")")
        case .notApplied(let last, let trigger):
            env.log("The preferences are back as recorded, but macOS still reports \(shown(last)), not the original \(shown(beforeLimit)), \(Int(grace)) s after \(trigger).")
            env.log("Set it in System Settings → Battery. --reset won't help: the preferences already hold the original and the record is cleared.")
            return ended(.restoreNotApplied("macOS still reports \(shown(last)) after \(trigger)"))
        case .unconfirmed(let last, let why):
            env.log("The preferences are back as recorded (\(shown(beforeLimit))); macOS still reported \(shown(last)) when the watch ended (\(why)).")
            env.log("macOS should take it at the battery's next percent change. Check with --macos-limit; if it still shows \(shown(last)) after that, set it in System Settings → Battery.")
            return ended(.restoreUnconfirmed("\(why); macOS still reported \(shown(last))"))
        case .stopped(let why, let last):
            env.log("Stopped while waiting: the preferences hold \(shown(beforeLimit)) again; macOS last reported \(shown(last)). It should take \(shown(beforeLimit)) at the battery's next percent change; check with --macos-limit.")
            return report(.interrupted(why))
        }
        // The charging must answer the restore too: stop under the original limit, or start again with none.
        if outcome == .pass {
            env.log("waiting for the charging to \(restoreWord) (up to \(restoreWait) s) …")
            switch observe(restorePhase, for: restoreWait, until: restoreSeen) {
            case .seen(let ma): env.log("\(form == .noLimit ? "charging" : "not charging"): \(ma) mA on a fresh gauge reading")
            case .notSeen(let last):
                outcome = .inconclusive("the original \(form == .noLimit ? "state (no limit)" : "limit") is back, but the battery \(form == .noLimit ? "hadn't started charging again" : "was still charging") \(restoreWait) s later (\(Self.describeLast(last)))")
            case .busy: outcome = .interrupted(Self.busyNote)
            case .unplugged: outcome = .inconclusive(Self.unpluggedNote)
            case .stopped(let why): outcome = .interrupted(why)
            }
        }
        return ended(outcome)
    }

    /// `unplugged`: a reading in the phase had the charger disconnected. A drain then reads as "not
    /// charging", and an unplug and replug within one gauge refresh can leave the deciding reading
    /// looking normal, so any such reading ends the phase.
    /// `busy`: the time ran out with the battery helping the charger, so its current says nothing about the limit.
    private enum Response { case seen(Int), notSeen(Int?), busy, unplugged, stopped(String) }

    static let busyNote = "the Mac was using more power than the charger gives"
    /// Why the restore watch ended at its cap: no sign of a fault, a slow charge can take longer than that.
    static let noPercentChange = "passed without the battery's percent changing"

    /// Why a restore watch ended when the charger was unplugged: the preferences are back, macOS takes
    /// them once it's plugged in again.
    static let unpluggedWhileRestoring = "the charger was unplugged"
    static let unpluggedNote = "the charger was unplugged during the check, so the battery's current says nothing about macOS's limit"

    static let changedElsewhereNote = "macOS's Charge Limit was changed elsewhere during the check"

    /// A check whose limit was changed under it. One already stopped keeps its reason: the person's Stop
    /// isn't started again by itself.
    private static func cutShort(_ o: Outcome) -> Outcome {
        if case .interrupted = o { return o }
        return .interrupted(changedElsewhereNote)
    }

    static func describeLast(_ ma: Int?) -> String { ma.map { "last fresh reading \($0) mA" } ?? "no fresh gauge reading" }

    /// Reads the battery once a second until a settled fresh gauge refresh (see
    /// `AdapterVerification.settledFresh`) has a current that `matches`, the time runs out, or a stop
    /// arrives. Only refreshes at least 10 s after this phase began count, so an old current can't decide it.
    private func observe(_ phase: String, for seconds: Int = Self.chargeWaitSeconds, until matches: (AdapterVerification.Sample) -> Bool) -> Response {
        let began = env.now()
        var samples: [AdapterVerification.Sample] = []
        for _ in 0..<seconds {
            if let why = env.stop.reason { return .stopped(why) }
            if let b = env.readBattery() {
                let at = env.now()
                samples.append(AdapterVerification.Sample(phase: phase, snapshot: b, inputW: env.inputPower(), at: at))
                let age = b.gaugeUpdatedAt.map { "\(max(0, Int(at) - $0)) s old" } ?? "age unknown"
                let fresh = AdapterVerification.isFresh(b, since: began) ? "  fresh" : ""
                env.log("  \(phase) plugged=\(b.isPluggedIn ? "yes" : "no ") current=\(b.amperageMA) mA (gauge \(age))  \(b.percent)%\(fresh)")
                if !b.isPluggedIn { return .unplugged }
                if let hit = AdapterVerification.settledFresh(samples, since: began).first(where: matches) {
                    return .seen(hit.snapshot.amperageMA)
                }
            }
            env.wait(1)
        }
        guard let last = AdapterVerification.settledFresh(samples, since: began).last else { return .notSeen(nil) }
        return Self.isAssisting(last.snapshot.amperageMA, inputW: last.inputW) ? .busy : .notSeen(last.snapshot.amperageMA)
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

    private enum TakenWatch {
        /// Seen after this many seconds; the second value says what came first, if anything did.
        case seen(TimeInterval, String?)
        /// Not seen within the grace after this trigger ("the battery went from 80% to 81%").
        case notApplied(Int?, String)
        /// Not seen, with no sign of a fault: the cap ran out or the charger was unplugged.
        case unconfirmed(Int?, String)
        case stopped(String, Int?)
    }

    /// Polls `battlimit` and the battery until macOS reports `limit`. Ends `notApplied` once
    /// `grace` has passed since the battery's percent changed or charging stopped (or
    /// since the start, if it wasn't charging; charging again calls that off), `unconfirmed` at the cap or on an unplugged reading, and
    /// `stopped` on a stop. `what`: the write being watched, for the log ("the restore").
    /// Logs only when something changes, plus once a minute.
    private func watchTaken(_ limit: Int?, grace: TimeInterval, what: String) -> TakenWatch {
        var waited: TimeInterval = 0
        let first = env.readBattery()
        let basePercent = first?.percent
        var trigger: (at: TimeInterval, what: String, percent: Bool)?
        if let first, chargingStopped(first.amperageMA) {
            trigger = (0, "\(what), with the battery not charging (\(first.amperageMA) mA)", false)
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
            if let b, !b.isPluggedIn { return .unconfirmed(last, Self.unpluggedWhileRestoring) }
            // Charging again, or helping a busy Mac: it was a pause, not the stop macOS takes a limit at.
            if let t = trigger, !t.percent, let b, !chargingStopped(b.amperageMA) { trigger = nil }
            if trigger == nil, let b {
                if let p = basePercent, b.percent != p {
                    trigger = (waited, "the battery went from \(p)% to \(b.percent)%", true)
                } else if chargingStopped(b.amperageMA) {
                    trigger = (waited, "charging stopped (\(b.amperageMA) mA)", false)
                }
                if let t = trigger { env.log("  +\(Int(waited)) s: \(t.what)") }
            }
            if let t = trigger, waited - t.at >= grace { return .notApplied(last, t.what) }
            if waited >= Self.restoreCapSeconds {
                return .unconfirmed(last, "\(Int(Self.restoreCapSeconds)) s \(Self.noPercentChange)")
            }
            if let why = env.stop.reason { return .stopped(why, last) }
            env.wait(Self.pollSeconds)
            waited += Self.pollSeconds
        }
    }

    /// `notSeen`: what macOS last reported, and when that was ("after 30 s").
    private enum Watch { case seen(TimeInterval), notSeen(Int?, String), unplugged, stopped(String) }

    /// The no-limit form's lower limit, set while the battery charges: waits for the next percent.
    private func watchLowered(to limit: Int) -> Watch {
        env.log("while charging macOS takes a lower limit at the battery's next percent (up to \(Int(Self.restoreCapSeconds)) s) …")
        switch watchTaken(limit, grace: Self.noLimitGraceSeconds, what: "the change") {
        case .seen(let after, _): return .seen(after)
        case .notApplied(let last, let trigger): return .notSeen(last, "\(Int(Self.noLimitGraceSeconds)) s after \(trigger)")
        case .unconfirmed(_, Self.unpluggedWhileRestoring): return .unplugged
        case .unconfirmed(let last, let why): return .notSeen(last, "(\(why))")
        case .stopped(let why, _): return .stopped(why)
        }
    }

    /// Polls `battlimit` until it reports `limit` (nil: no limit), the time runs out, or a stop arrives.
    private func watch(until limit: Int?) -> Watch {
        var waited: TimeInterval = 0
        var last: Int?
        while true {
            let now = env.readLimit()
            last = now.effectiveLimit
            env.log("  +\(Int(waited)) s: \(Self.describe(now))")
            if !now.isUnknown, last == limit { return .seen(waited) }
            if waited >= Self.settleSeconds { return .notSeen(last, "after \(Int(Self.settleSeconds)) s") }
            if let why = env.stop.reason { return .stopped(why) }
            env.wait(Self.pollSeconds)
            waited += Self.pollSeconds
        }
    }
}
