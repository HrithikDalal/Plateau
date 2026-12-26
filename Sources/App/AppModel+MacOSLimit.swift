import Foundation

// macOS's Charge Limit changed for a while (Top up, calibration, a pause) and put back. One route: compare
// what the helper last said the preferences hold with what's wanted, and take one step
// (`ChargeController.reconcileMacOSLimit`). A request's own outcome only decides what to tell the person
// and when to try again, never what macOS is believed to hold.

/// What a request to change macOS's limit came to.
enum MacOSLimitSend: Equatable {
    case done, changedElsewhere
    /// The helper said no, or there was none to ask: nothing was changed.
    case refused(String)
    /// No answer in time. It may have been carried out.
    case noAnswer
}

extension AppModel {
    /// After the helper refused a change, wait this long before asking again; after no answer, less.
    static let liftRetryDelay: TimeInterval = 30
    static let noAnswerRetryDelay: TimeInterval = 10
    /// How long a limit chosen in Plateau goes before another that the helper reports next.
    static let choiceStands: TimeInterval = 600
    /// After a refused heat pause, the next one waits as long as between two heat pauses.
    static let heatRetryDelay: TimeInterval = 300

    /// The preferences say macOS's limit is off: Charge to Full Now, or 100% in System Settings.
    var limitPrefsOff: Bool { link.macOSLimitPrefs.map { $0.limitOn == nil } ?? false }

    /// Plateau can set macOS's limit, and it's off: macOS charges to 100% until one is set again. Not while a
    /// limit just chosen is on its way.
    var limitSwitchedOff: Bool {
        canSetMacOSLimit && limitPrefsOff && limitWork.outstanding == 0 && limitInForce >= 100
    }

    /// Under "Charge limit" in the popover: whose limit it is. Nil when there's nothing to say.
    var limitSource: String? {
        if nothingHoldsALimit || limitSwitchedOff { return "Off in macOS" }
        return limitHeldByMacOS || canSetMacOSLimit ? "macOS's own limit" : nil
    }

    /// The limit macOS should hold for a while instead of the user's: a pause's level, else 100% for Top up
    /// and calibration (which charge to 100%), else none. The simulator's are pretend: they never want one.
    /// Only calibration's two charge steps lift it. In the discharge steps it's back: asleep, with the
    /// charger on, the battery would otherwise charge to 100% again.
    var temporaryLimitWanted: Int? {
        guard !simulation else { return nil }
        let calibrationCharges = controller.calibration.map { $0.phase == .chargeToFull || $0.phase == .rechargeToFull } ?? false
        return requested.limitHold ?? (controller.topUpActive || calibrationCharges ? 100 : nil)
    }

    /// The limit the person chose, whether or not macOS follows it yet: what a pause is measured against.
    var limitChosen: Int {
        guard canSetMacOSLimit, !limitPrefsOff else { return limitInForce }
        return controller.macOSLimitLiftedFrom ?? (limitWork.outstanding > 0 ? pendingMacOSLimit?.value : nil)
            ?? link.macOSLimitPrefs?.limitOn ?? limitInForce
    }

    /// macOS still holds another limit (or none) than the one the person set from Plateau, and says so.
    var limitSetByHandWaits: Bool {
        guard limitHeldByMacOS || macOSLimitOff, snapshot?.isPluggedIn == true, let chosen = link.macOSLimitPrefs?.limitOn, macOSLimit != chosen else { return false }
        return limitWork.neverTaken == chosen
            || (limitWork.setByHand == chosen && macOSLimitAwaitingNextPercent?.value == chosen)
    }

    /// The helper has reported the preferences since the last change was asked for, and none is under way.
    private var limitPrefsAreCurrent: Bool { limitWork.outstanding == 0 && limitPrefsHeard }

    /// A heat pause goes on as long as its limit is there, as last heard: while the helper can't be reached
    /// for a moment, and where Plateau may no longer set the limit. The charger isn't switched off too.
    var heatHoldStands: Bool {
        guard !simulation, let hold = controller.heatHoldAt else { return false }
        return controller.holdLanded(at: hold) && link.macOSLimitPrefs?.limitOn == hold
    }

    /// A heat pause may hold the limit now.
    var heatMayHoldLimit: Bool {
        simulation || heatHoldStands || (canStartHold && !limitWork.heatHoldFailed && !limitWork.heatRefused.blocks(at: currentDate()))
    }

    // MARK: Each reading

    func manageMacOSLimitLift() {
        guard !simulation else { putBackWhileSimulating(); return }
        guard limitPrefsAreCurrent, let prefs = link.macOSLimitPrefs,
              !setupCheckInProgress(now: currentDate()) else { return }
        forgetUnseenLimit(unless: prefs.limitOn)        // chosen again in System Settings since
        // Where Plateau can't change the limit it still looks: the helper may have put it back itself (the
        // limit's check was switched off), or somebody chose another.
        let mayChange = canSetMacOSLimit
        let hold = limitHold
        if hold == nil { limitWork.watchedHold = nil }
        let hadRecord = controller.macOSLimitLiftedFrom != nil
        var next = controller
        switch next.reconcileMacOSLimit(wanted: mayChange ? temporaryLimitWanted : nil, prefs: prefs) {
        case .none:
            if next != controller { controller = next }
            if !mayChange, !hadRecord, hold != nil, helper == .connected { endHolds(saying: "Plateau can't set macOS's Charge Limit any more") }
            if let hold, controller.holdLanded(at: hold) { watchHold(hold) }
        case .send(let value, let over):
            // While the helper is away the battery still shows whether a pause holds.
            if !mayChange, let hold, controller.holdLanded(at: hold) { watchHold(hold) }
            guard mayChange, !limitWork.retry.blocks(at: currentDate()) else { return }
            controller = next       // saved before anything is sent
            sendTemporaryLimit(value, over: over)
        case .finished:
            controller = next
            forgetUnseenLimit(unless: prefs.limitOn)
            if hold != nil { endHolds(saying: "your limit was put back") }
        case .changedElsewhere(let now, let yours):
            if replacesEarlierChoice(now) { return }        // the next look sends it on
            let ended = controller.pausedAt != nil ? "the pause" : controller.topUpActive ? "the Top up"
                : controller.calibration != nil ? "the calibration" : nil
            controller = next
            forgetUnseenLimit(unless: now)
            controller.endHolds(now: currentDate())
            controller.stopTopUp()
            controller.stopCalibration()
            lastActionMessage = Self.changedWhileLiftedMessage(now, back: yours, ended: ended)
        case .limitOff:
            guard hold != nil else { return }
            // macOS doesn't switch it on again after Charge to Full Now (SAFETY §1a), so don't promise that.
            endHolds(saying: "macOS's Charge Limit was switched off, so it charges to 100%"
                     + (controller.macOSLimitLiftedFrom.map { ". Set your \($0)% limit again to get it back" } ?? ""))
        }
    }

    /// The limit there isn't Plateau's, but the person chose another in Plateau before a second reply could
    /// have told of it: theirs from Plateau is the later choice.
    private func replacesEarlierChoice(_ now: Int?) -> Bool {
        guard let chosen = limitWork.chosenMeanwhile, link.macOSLimitPrefsSince <= chosen.afterReply + 1, let now else { return false }
        // The helper is asked at once. After a long outage the limit there is more likely the later choice.
        guard (0..<Self.choiceStands).contains(currentDate().timeIntervalSince(chosen.at)) else {
            limitWork.chosenMeanwhile = nil
            return false
        }
        // Kept until a reply made after the choice: System Settings may have moved again before it.
        if link.macOSLimitPrefsCount > chosen.afterReply { limitWork.chosenMeanwhile = nil }
        controller.replaceLimit(now, with: chosen.value)
        return true
    }

    /// The pause's limit is in the preferences; whether macOS follows it shows in `battlimit` and the battery.
    private func watchHold(_ hold: Int) {
        limitWork.heatRefused.clear()
        guard let s = snapshot, s.isPluggedIn else { return }
        if limitWork.watchedHold != hold {
            limitWork.watchedHold = hold
            // Already there from an earlier pause, so nothing was sent: macOS gets its time to take it all the same.
            if pendingMacOSLimit == nil, macOSLimitAwaitingNextPercent == nil, macOSLimit != hold {
                macOSLimitTracker.sent(hold, at: currentDate())
            }
        }
        let settled = pendingMacOSLimit == nil && macOSLimitAwaitingNextPercent == nil
        let above = settled && (macOSLimit ?? 0) > hold
        // macOS stops at the limit or one percent later; further on it isn't following it.
        let chargedPast = batteryCharging && s.percent > hold + 1
        guard limitWork.holdNotTaken || above || macOSFullCharge.active || chargedPast else {
            limitWork.holdDoubtedAfterReply = nil
            return
        }
        let connected = helper == .connected
        if connected {
            // A limit chosen elsewhere shows in macOS's report before the helper names it: ask it first.
            guard let doubted = limitWork.holdDoubtedAfterReply else {
                limitWork.holdDoubtedAfterReply = link.macOSLimitPrefsCount
                askHelperSoon()
                return
            }
            guard link.macOSLimitPrefsCount > doubted else { return }
        } else if !chargedPast { return }
        if controller.heatHoldAt != nil { limitWork.heatHoldFailed = true }
        limitWork.holdNotTaken = false
        limitWork.holdDoubtedAfterReply = nil
        controller.endHolds(now: currentDate(), neverHeld: true)
        lastActionMessage = connected
            ? "Charging isn't paused: macOS didn't hold the limit at \(hold)%. "
                + (controller.topUpActive ? "Your Top up goes on." : "Your \(controller.macOSLimitLiftedFrom ?? limitInForce)% limit comes back.")
            : "Charging isn't paused any more: the battery is charging past \(hold)%."
    }

    /// The put-back on entering the simulator failed: the real Mac's limit is tried again from here too.
    private func putBackWhileSimulating() {
        guard launchMode == .normal, helperMayBeListening, limitWork.outstanding == 0, !limitWork.retry.blocks(at: currentDate()),
              let likely = controller.macOSLimitLikelyNow() else { return }
        refreshHelper(force: false)     // nothing else asks it here, and a limit that was off may be on again
        var next = controller
        let known = limitPrefsAreCurrent ? link.macOSLimitPrefs : nil
        if known == nil, controller.macOSLimitUnsure(before: nil) { return }        // that answer tells
        switch next.reconcileMacOSLimit(wanted: nil, prefs: known ?? MCLValues(featureState: 1, limit: likely)) {
        case .none, .limitOff: return
        case .finished: controller = next
        case .changedElsewhere(let now, let yours):
            if replacesEarlierChoice(now) { return }        // the next look sends it on
            controller = next
            lastActionMessage = Self.changedWhileLiftedMessage(now, back: yours, ended: nil)
        case .send(let value, let over):
            controller = next
            sendTemporaryLimit(value, over: over)
        }
    }

    /// A limit that was sent and is no longer the one there isn't waited for.
    private func forgetUnseenLimit(unless now: Int?) {
        if let p = pendingMacOSLimit, p.value != now { pendingMacOSLimit = nil }
        if let a = macOSLimitAwaitingNextPercent, a.value != now { macOSLimitAwaitingNextPercent = nil }
    }

    private func endHolds(saying why: String) {
        controller.endHolds(now: currentDate())
        lastActionMessage = "Charging isn't paused any more: \(why)."
    }

    // MARK: Requests

    private func sendTemporaryLimit(_ value: Int, over: Int) {
        if value == limitHold { limitWork.holdNotTaken = false }
        requestLimit(value, over: over) { [weak self] outcome, _ in
            guard let self else { return }
            switch outcome {
            case .done, .changedElsewhere: return       // the next look at the preferences decides
            case .noAnswer: self.limitWork.retry.start(at: self.currentDate(), for: Self.noAnswerRetryDelay)
            case .refused(let why):
                // Later, not straight away: the refusal itself triggers a tick, and an immediate retry
                // would loop as fast as the helper can refuse.
                self.limitWork.retry.start(at: self.currentDate(), for: Self.liftRetryDelay)
                self.temporaryLimitRefused(value, why: why)
                // The helper's own refusal says what the preferences hold; with no helper to ask, nothing was sent.
                if !self.limitPrefsAreCurrent { self.controller.forgetUnsentLimitChange() }
            }
        }
    }

    /// What needed the limit changed stops and says why. A Top up that was paused goes on when it can, and
    /// a put-back is tried again.
    private func temporaryLimitRefused(_ value: Int, why: String) {
        if value == controller.pausedAt || value == controller.heatHoldAt {
            // Heat protection asks again by itself, so its refusal is said once.
            let saidBefore = controller.pausedAt == nil && limitWork.heatRefused.started
            if controller.heatHoldAt != nil { limitWork.heatRefused.start(at: currentDate(), for: Self.heatRetryDelay) }
            controller.endHolds(now: currentDate(), neverHeld: true)
            if !saidBefore { lastActionMessage = "Charging wasn't paused: macOS's Charge Limit couldn't be changed." }
        } else if value == 100, temporaryLimitWanted == 100, controller.macOSLimitLiftedBefore == controller.macOSLimitLiftedFrom {
            let what = controller.calibration != nil ? "Calibration" : "Top up"
            controller.stopTopUp()
            controller.stopCalibration()
            lastActionMessage = "\(what) stopped: macOS's Charge Limit couldn't be lifted to 100%."
        } else if !simulation {     // the simulator shows it as a notice until it's done
            lastActionMessage = "macOS's Charge Limit wasn't changed: \(why)"
        }
    }

    /// Sends one limit. `done` gets the outcome and whether a later request has replaced this one.
    func requestLimit(_ value: Int, over: Int?, _ done: @escaping (MacOSLimitSend, _ superseded: Bool) -> Void) {
        macOSLimitTracker.sent(value, at: currentDate())
        limitWork.setByHand = over == nil ? value : nil
        limitWork.neverTaken = nil
        limitWork.sent += 1
        limitWork.outstanding += 1
        let number = limitWork.sent
        helperSend(HelperRequest(command: .setMacOSLimit, macOSLimit: value, macOSLimitOnlyOver: over)) { [weak self] r in
            guard let self else { return }
            let outcome = self.takeLimitReply(r)
            self.limitWork.outstanding = max(0, self.limitWork.outstanding - 1)
            let superseded = number != self.limitWork.sent
            switch outcome {
            case .done, .noAnswer: break
            case .changedElsewhere, .refused: if !superseded { self.pendingMacOSLimit = nil }
            }
            done(outcome, superseded)
            self.lastSystemLimitRead = .distantPast       // re-read battlimit on the next tick
            self.tick(advanceSimulation: false)
        }
    }

    /// Takes in the answer to a request that may have changed the limit. The preferences count as known
    /// again from this answer if it carries them, else from the next one that does.
    private func takeLimitReply(_ r: Result<HelperResponse, Error>) -> MacOSLimitSend {
        limitWork.prefsNeededPast = link.macOSLimitPrefsCount
        switch r {
        case .success(let resp):
            guard let failure = link.absorb(resp, now: currentDate()) else { return .done }
            return resp.macOSLimitChangedElsewhere == true ? .changedElsewhere : .refused(failure)
        case .failure(let e):
            askHelperSoon()
            if e is NotInNormalMode { return .refused("\(e)") }
            switch e as? HelperClient.ClientError {
            case .notInstalled?, .connectFailed?, .incompatible?: return .refused("\(e)")
            default: return .noAnswer
            }
        }
    }

    // MARK: At once

    /// Puts the limit back, or to the temporary limit still `wanted`, and waits for the helper's answer: for
    /// quitting, before sleep and on entering the simulator, when the next reading may never come or come
    /// hours later. It goes behind the requests still queued, so none of them can undo it. True when nothing
    /// of Plateau's is left to put back after it; otherwise the record stays for later.
    @discardableResult
    func settleMacOSLimitNow(wanted: Int? = nil) -> Bool {
        guard let likely = controller.macOSLimitLikelyNow(wanted: wanted) else { return false }
        var prefs = MCLValues(featureState: 1, limit: likely)
        if limitPrefsAreCurrent, let known = link.macOSLimitPrefs { prefs = known }
        // A limit last heard of as off may be on again.
        let unsure = !limitPrefsAreCurrent && controller.macOSLimitUnsure(before: wanted)
        if unsure || prefs.limitOn == nil {
            guard let r = helperSendAndWait(HelperRequest(command: .status)) else { return false }
            _ = takeLimitReply(r)
            guard limitPrefsHeard, let now = link.macOSLimitPrefs else { return false }
            prefs = now
        }
        for _ in 0..<4 {
            var next = controller
            switch next.reconcileMacOSLimit(wanted: wanted, prefs: prefs) {
            case .none, .limitOff:
                return false
            case .finished:
                controller = next
                forgetUnseenLimit(unless: prefs.limitOn)
                return true
            case .changedElsewhere(let now, let yours):
                if replacesEarlierChoice(now) { continue }
                controller = next
                forgetUnseenLimit(unless: now)
                lastActionMessage = Self.changedWhileLiftedMessage(now, back: yours, ended: nil)
                return true
            case .send(let value, let over):
                controller = next
                let request = HelperRequest(command: .setMacOSLimit, macOSLimit: value, macOSLimitOnlyOver: over)
                guard let r = helperSendAndWait(request) else {
                    limitWork.prefsNeededPast = link.macOSLimitPrefsCount
                    return false
                }
                let outcome = takeLimitReply(r)
                if outcome == .done { macOSLimitTracker.sent(value, at: currentDate()) }
                lastSystemLimitRead = .distantPast
                guard outcome == .done || outcome == .changedElsewhere, limitPrefsHeard, let now = link.macOSLimitPrefs else {
                    if case .refused = outcome, !limitPrefsHeard { controller.forgetUnsentLimitChange() }   // no helper to ask
                    return false
                }
                prefs = now
            }
        }
        return false
    }

    private var limitPrefsHeard: Bool { link.macOSLimitPrefsCount > limitWork.prefsNeededPast }

    /// The helper has named the preferences before, but they may have changed since.
    var limitPrefsOutdated: Bool { link.macOSLimitPrefs != nil && !limitPrefsHeard }

    /// `ended`: what the change stopped ("the pause"), nil when nothing was running any more.
    static func changedWhileLiftedMessage(_ now: Int?, back: Int, ended: String?) -> String {
        if now == back {
            return "The charge limit was set back to \(back)% outside Plateau, so \(ended.map { "\($0) ended" } ?? "Plateau left it there")."
        }
        return "The charge limit was \(now.map { "changed to \($0)%" } ?? "switched off") outside Plateau, so \(ended.map { "\($0) ended and " } ?? "")your earlier \(back)% wasn't put back."
    }

    /// What's under way with macOS's limit. Not saved: the record that must survive is the controller's.
    struct LimitWork {
        /// Requests sent, and those not answered yet.
        var sent = 0
        var outstanding = 0
        /// `HelperLink.macOSLimitPrefsCount` must be past this before the preferences count as known.
        var prefsNeededPast = 0
        var retry = Wait()
        /// `battlimit` never showed the pause's limit in the time macOS gets.
        var holdNotTaken = false
        /// A limit the person set that macOS takes only at the next percent, or never took: until it's the
        /// one in force, the limit shown is the one macOS reports.
        var setByHand: Int?
        var neverTaken: Int?
        /// The pause's limit that is being watched, once the preferences hold it.
        var watchedHold: Int?
        /// macOS doesn't seem to hold the pause's limit: judged by the reply after this many.
        var holdDoubtedAfterReply: Int?
        /// A limit the person chose while Plateau had it changed, and the replies heard until then.
        var chosenMeanwhile: (value: Int, afterReply: Int, at: Date)?
        /// macOS didn't hold the limit for heat protection: the charger switch does it until the next unplug.
        var heatHoldFailed = false
        /// The helper refused a heat pause: the limit is tried again after a while.
        var heatRefused = Wait()
    }

    /// A wait that a clock set back ends instead of stretching.
    struct Wait {
        private var from = Date.distantPast
        private var length: TimeInterval = 0
        var started: Bool { length > 0 }
        mutating func start(at now: Date, for length: TimeInterval) { from = now; self.length = length }
        mutating func clear() { length = 0 }
        func blocks(at now: Date) -> Bool { now >= from && now.timeIntervalSince(from) < length }
    }
}
