import Foundation

// Pause charging, and what a pause that holds macOS's Charge Limit (heat protection's too) means for the
// screens. The rules are ChargeController's; the limit itself is sent by `manageMacOSLimitLift`.

extension AppModel {
    /// The helper is built from this app's own helper code. An older one can't put a paused limit back in
    /// every case (`HelperRequest.macOSLimitExpected`), so nothing is paused through it.
    var helperIsThisBuild: Bool { link.helperBuild == BuildInfo.helperSource }

    /// Plateau can hold macOS's limit at the charge for a while (the simulator holds its own battery).
    var canHoldLimit: Bool { simulation || (canSetMacOSLimit && helperIsThisBuild) }

    /// Where a pause holds macOS's limit right now; nil without one, and in the simulator.
    var limitHold: Int? { simulation ? nil : requested.limitHold }

    /// macOS reports the pause's limit, or one under it.
    var holdTaken: Bool {
        guard let hold = limitHold, let reported = macOSLimit else { return false }
        return reported <= hold
    }

    private var batteryCharging: Bool { snapshot.map { $0.isCharging || $0.amperageMA > 50 } ?? false }

    /// The pause is set and the battery still charges up to it: macOS takes a new limit mid-charge only at
    /// the next percent (SAFETY §2).
    var pauseOnItsWay: Bool {
        guard let hold = limitHold, controller.macOSLimitLiftedFrom != nil, controller.macOSLimitLiftedTo == hold,
              batteryCharging, let s = snapshot, s.isPluggedIn else { return false }
        return holdTaken ? s.percent < hold : pendingMacOSLimit?.value == hold || macOSLimitAwaitingNextPercent?.value == hold
    }

    /// macOS is holding the pause at this charge. It can rest a little under its limit.
    func macOSHoldsPause(at percent: Int) -> Bool {
        guard let hold = limitHold else { return false }
        return holdTaken && (percent >= hold || !batteryCharging)
    }

    static let pauseOnItsWayNotice = "Charging pauses when the battery's percentage next changes, usually within a few minutes: macOS doesn't change its limit mid-charge."

    /// Why charging can't be paused now: a full sentence and a caption short enough for a button.
    var pauseBlocker: (full: String, short: String)? {
        if readingLost { return Self.readingLostReason }
        if !canUse(.pauseCharging) { return unavailableReason(.pauseCharging) }
        if !canHoldLimit { return ("Plateau's helper is from another version; update it first", "Update helper") }
        if controller.calibration != nil { return ("Calibration is running; stop it first", "Calibrating") }
        if !effectivelyPluggedIn { return ("Plug in the charger first", "Plug in first") }
        if let why = helperBusy { return why }
        if controller.manualDischargeTarget != nil || automaticDischargeRunning {
            return ("The battery is discharging, so nothing is charging", "Discharging")
        }
        guard let p = snapshot?.percent else { return ("There's no battery reading yet", "No reading yet") }
        if macOSFullCharge.chargingPastLimit {
            return ("macOS is charging past its own limit to 100%, and Plateau can't stop that", "macOS is charging")
        }
        let limit = controller.topUpActive ? 100 : limitInForce
        switch ChargeController.pauseLevel(percent: p, charging: batteryCharging, limit: limit) {
        case .at: return nil
        case .tooLow:
            let lowest = SystemChargeLimit.settableRange.lowerBound
            return ("macOS takes no limit under \(lowest)%, so charging can't be paused yet", "Under \(lowest)%")
        case .limitStopsIt:
            return (batteryCharging && p < limit ? "Charging stops at the \(limit)% limit in a moment"
                    : "Charging is already stopped by the \(limit)% limit", "At the limit")
        }
    }

    /// Pauses charging at the charge now, or returns why it didn't. Already paused: nothing to do.
    @discardableResult
    func startPause() -> String? {
        guard controller.pausedAt == nil else { return nil }
        if let why = pauseBlocker?.full { return why }
        guard let p = snapshot?.percent else { return Self.readingLostReason.full }
        let limit = controller.topUpActive ? 100 : limitInForce
        // The simulator stops its battery at once, so its pause is at the charge itself.
        guard case .at(let level) = ChargeController.pauseLevel(percent: p, charging: batteryCharging && !simulation, limit: limit)
        else { return "Charging can't be paused right now" }
        controller.startPause(at: controller.heatHoldAt ?? level)
        lastActionMessage = nil
        tick(advanceSimulation: false)
        return nil
    }

    func stopPause() { controller.stopPause(); tick(advanceSimulation: false) }

    /// The button: pauses or resumes; a refusal is said where the result shows.
    func togglePause() {
        if controller.pausedAt != nil { stopPause() } else if let why = startPause() { sayPauseRefused(why) }
    }

    func sayPauseRefused(_ why: String) { say("Charging wasn't paused: \(why.lowercasedFirst).") }

    /// What a pause ends with, in the question, the schedule's hint and the control's help.
    nonisolated static let pauseLasts = "until you resume it, unplug or quit Plateau"
}
