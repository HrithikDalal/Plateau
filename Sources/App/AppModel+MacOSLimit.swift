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

    /// The preferences say macOS's limit is off (or macOS is charging to 100% with it set aside).
    var limitPrefsOff: Bool { link.macOSLimitPrefs.map { $0.limitOn == nil } ?? false }

    /// The limit macOS should hold for a while instead of the user's: a pause's level, else 100% for Top up
    /// and calibration (which charge to 100%), else none.
    var temporaryLimitWanted: Int? {
        requested.limitHold ?? (controller.topUpActive || controller.calibration != nil ? 100 : nil)
    }

    /// The limit the person chose, whether or not macOS follows it yet: what a pause is measured against.
    var limitChosen: Int {
        guard canSetMacOSLimit, !limitPrefsOff else { return limitInForce }
        return controller.macOSLimitLiftedFrom ?? (limitWork.outstanding > 0 ? pendingMacOSLimit?.value : nil)
            ?? link.macOSLimitPrefs?.limitOn ?? limitInForce
    }

    /// macOS still holds another limit than the one the person set from Plateau, and says so.
    var limitSetByHandWaits: Bool {
        guard limitHeldByMacOS, snapshot?.isPluggedIn == true, let chosen = link.macOSLimitPrefs?.limitOn, macOSLimit != chosen else { return false }
        return limitWork.neverTaken == chosen
            || (limitWork.setByHand == chosen && macOSLimitAwaitingNextPercent?.value == chosen)
    }

    /// The helper has reported the preferences since the last change was asked for, and none is under way.
    private var limitPrefsAreCurrent: Bool {
        limitWork.outstanding == 0 && link.macOSLimitPrefsCount > limitWork.prefsNeededPast
    }

    /// A heat pause that holds the limit goes on while the helper can't be reached for a moment, and also
    /// where Plateau may no longer set the limit: it's still there, so the charger isn't switched off too.
    var heatHoldStands: Bool {
        guard !simulation, let hold = controller.heatHoldAt, controller.macOSLimitLiftedTo == hold else { return false }
        if case .error = helper { return true }
        return controller.holdLanded(at: hold) && link.macOSLimitPrefs?.limitOn == hold
    }

    /// A heat pause may hold the limit now.
    var heatMayHoldLimit: Bool {
        simulation || heatHoldStands || (canStartHold && !limitWork.heatHoldFailed)
    }

    // MARK: Each reading

    func manageMacOSLimitLift() {
        guard !simulation, limitPrefsAreCurrent, let prefs = link.macOSLimitPrefs,
              !setupCheckInProgress(now: currentDate()) else { return }
        // Where Plateau can't change the limit it still looks: the helper may have put it back itself (the
        // limit's check was switched off), or somebody chose another.
        let mayChange = canSetMacOSLimit
        let hold = limitHold
        let hadRecord = controller.macOSLimitLiftedFrom != nil
        var next = controller
        switch next.reconcileMacOSLimit(wanted: mayChange ? temporaryLimitWanted : nil, prefs: prefs) {
        case .none:
            if next != controller { controller = next }
            if !mayChange, !hadRecord, hold != nil, helper == .connected { endHolds(saying: "Plateau can't set macOS's Charge Limit any more") }
            if let hold, controller.holdLanded(at: hold) { watchHold(hold) }
        case .send(let value, let over):
            guard mayChange, currentDate() >= limitWork.retryAfter else { return }
            controller = next       // saved before anything is sent
            sendTemporaryLimit(value, over: over)
        case .finished:
            controller = next
            forgetUnseenLimit(unless: prefs.limitOn)
            if hold != nil { endHolds(saying: "your limit was put back") }
            if let notHeld = limitWork.notHeld {
                lastActionMessage = "Charging isn't paused: macOS didn't hold the limit at \(notHeld)%. Your \(limitInForce)% limit is back."
            }
            limitWork.notHeld = nil
        case .changedElsewhere(let now, let yours):
            controller = next
            forgetUnseenLimit(unless: now)
            limitWork.notHeld = nil
            controller.endHolds(now: currentDate())
            controller.stopTopUp()
            controller.stopCalibration()
            lastActionMessage = Self.changedWhileLiftedMessage(now, back: yours)
        case .limitOff:
            guard hold != nil else { return }
            endHolds(saying: "macOS's Charge Limit was switched off, or macOS is charging to 100%"
                     + (controller.macOSLimitLiftedFrom.map { ". Your \($0)% limit comes back once it's on again" } ?? ""))
        }
    }

    /// The pause's limit is in the preferences; whether macOS follows it shows in `battlimit` and the battery.
    private func watchHold(_ hold: Int) {
        guard snapshot?.isPluggedIn == true else { return }
        if limitWork.watching != hold {
            // Plateau was opened again during the pause: macOS gets the same time to take the limit.
            limitWork.watching = hold
            if !holdTaken { macOSLimitTracker.sent(hold, at: currentDate()) }
            return
        }
        let settled = pendingMacOSLimit == nil && macOSLimitAwaitingNextPercent == nil
        let above = settled && (macOSLimit ?? 0) > hold
        guard limitWork.holdNotTaken || above || macOSFullCharge.active else { return }
        if controller.heatHoldAt != nil { limitWork.heatHoldFailed = true }
        limitWork.notHeld = hold
        limitWork.holdNotTaken = false
        controller.endHolds(now: currentDate(), neverHeld: true)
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
        if value == limitHold { limitWork.watching = value; limitWork.holdNotTaken = false }
        requestLimit(value, over: over) { [weak self] outcome, _ in
            guard let self else { return }
            switch outcome {
            case .done, .changedElsewhere: return       // the next look at the preferences decides
            case .noAnswer: self.limitWork.retryAfter = self.currentDate() + Self.noAnswerRetryDelay
            case .refused(let why):
                // Later, not straight away: the refusal itself triggers a tick, and an immediate retry
                // would loop as fast as the helper can refuse.
                self.limitWork.retryAfter = self.currentDate() + Self.liftRetryDelay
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
            if controller.heatHoldAt != nil { limitWork.heatHoldFailed = true }
            controller.endHolds(now: currentDate(), neverHeld: true)
            lastActionMessage = "Charging wasn't paused: macOS's Charge Limit couldn't be changed."
        } else if value == 100, temporaryLimitWanted == 100, controller.macOSLimitLiftedBefore == controller.macOSLimitLiftedFrom {
            let what = controller.calibration != nil ? "Calibration" : "Top up"
            controller.stopTopUp()
            controller.stopCalibration()
            lastActionMessage = "\(what) stopped: macOS's Charge Limit couldn't be lifted to 100%."
        } else {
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

    /// Puts the limit back and waits for the helper's answer: for quitting, before sleep and on entering the
    /// simulator, when the next reading may never come or come hours later. It goes behind the requests
    /// still queued, so none of them can undo it. True when nothing of Plateau's is left to put back after
    /// it; otherwise the record stays for later.
    @discardableResult
    func putBackMacOSLimitNow() -> Bool {
        guard let likely = controller.macOSLimitLikelyNow else { return false }
        var prefs = MCLValues(featureState: 1, limit: likely)
        if limitPrefsAreCurrent, let known = link.macOSLimitPrefs { prefs = known }
        for _ in 0..<3 {
            var next = controller
            switch next.reconcileMacOSLimit(wanted: nil, prefs: prefs) {
            case .none, .limitOff:
                return false
            case .finished:
                controller = next
                forgetUnseenLimit(unless: prefs.limitOn)
                return true
            case .changedElsewhere(let now, let yours):
                controller = next
                forgetUnseenLimit(unless: now)
                lastActionMessage = Self.changedWhileLiftedMessage(now, back: yours)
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
                guard outcome == .done || outcome == .changedElsewhere, limitPrefsHeard, let now = link.macOSLimitPrefs else { return false }
                prefs = now
            }
        }
        return false
    }

    private var limitPrefsHeard: Bool { link.macOSLimitPrefsCount > limitWork.prefsNeededPast }

    static func changedWhileLiftedMessage(_ now: Int?, back: Int) -> String {
        "macOS's Charge Limit was changed to \(now.map { "\($0)%" } ?? "no limit") while Plateau had it changed, so Plateau left it there instead of putting \(back)% back."
    }

    /// What's under way with macOS's limit. Not saved: the record that must survive is the controller's.
    struct LimitWork: Equatable {
        /// Requests sent, and those not answered yet.
        var sent = 0
        var outstanding = 0
        /// `HelperLink.macOSLimitPrefsCount` must be past this before the preferences count as known.
        var prefsNeededPast = 0
        var retryAfter = Date.distantPast
        /// The pause's limit being watched, and `battlimit` never showed it in the time macOS gets.
        var watching: Int?
        var holdNotTaken = false
        /// A limit the person set that macOS takes only at the next percent, or never took: until it's the
        /// one in force, the limit shown is the one macOS reports.
        var setByHand: Int?
        var neverTaken: Int?
        /// The percentage of the pause that ended because macOS didn't hold it, until the limit is back.
        var notHeld: Int?
        /// Holding the limit didn't work for heat protection: the charger switch does it until the next unplug.
        var heatHoldFailed = false
    }
}
