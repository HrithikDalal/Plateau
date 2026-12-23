import Foundation

// Pause charging, and what a pause that holds macOS's Charge Limit (heat protection's too) means for the
// screens. The rules are ChargeController's; the limit itself is sent from AppModel+MacOSLimit.swift.

extension AppModel {
    /// The helper is built from this app's own helper code. Another one may not say what macOS's preferences
    /// hold (`HelperResponse.macOSLimitPrefs`), so nothing is paused through it.
    var helperIsThisBuild: Bool { link.helperBuild == BuildInfo.helperSource }

    /// Plateau can hold macOS's limit at the charge for a while (the simulator holds its own battery).
    var canHoldLimit: Bool { simulation || (canSetMacOSLimit && helperIsThisBuild) }

    /// And right now: macOS's limit is on, and no setup check is using it.
    var canStartHold: Bool {
        simulation || (canHoldLimit && link.macOSLimitPrefs?.limitOn != nil && !setupCheckInProgress(now: currentDate()))
    }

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
        guard let hold = limitHold, controller.holdLanded(at: hold), snapshot?.isPluggedIn == true, !macOSFullCharge.active else { return false }
        return batteryCharging || !holdTaken
    }

    /// macOS has taken the pause's limit and nothing charges. The battery can rest a little under it.
    var macOSHoldsPause: Bool { limitHold != nil && holdTaken && !batteryCharging }

    static let pauseOnItsWayNotice = "Charging pauses when the battery's percentage next changes, usually within a few minutes: macOS doesn't change its limit mid-charge."

    /// Why charging can't be paused now: a full sentence and a caption short enough for a button.
    var pauseBlocker: (full: String, short: String)? {
        if readingLost { return Self.readingLostReason }
        if !canUse(.pauseCharging) { return unavailableReason(.pauseCharging) }
        if !canHoldLimit { return ("Plateau's helper is from another version; update it first", "Update helper") }
        if setupCheckInProgress(now: currentDate()) { return ("A check is running; charging can be paused when it's done", "Checking") }
        if !canStartHold {
            return limitPrefsOff
                ? ("macOS's Charge Limit is off, and Plateau couldn't switch it off again after a pause. Set a limit first", "Limit is off")
                : ("The helper hasn't said what macOS's Charge Limit is yet", "One moment")
        }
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
        let limit = controller.topUpActive ? 100 : limitChosen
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
        let limit = controller.topUpActive ? 100 : limitChosen
        // The simulator stops its battery at once, so its pause is at the charge itself.
        guard case .at(let level) = ChargeController.pauseLevel(percent: p, charging: batteryCharging && !simulation, limit: limit)
        else { return "Charging can't be paused right now" }
        limitWork.retryAfter = .distantPast     // asked for now: an earlier refusal doesn't hold it up
        controller.startPause(at: controller.heatHoldAt ?? level)
        lastActionMessage = nil
        tick(advanceSimulation: false)
        return nil
    }

    func stopPause() {
        limitWork.retryAfter = .distantPast
        controller.stopPause()
        tick(advanceSimulation: false)
    }

    /// Answers the schedule once its pause is set, or has ended before it was.
    func settlePause() {
        guard let settle = pauseSettle else { return }
        if let at = controller.pausedAt {
            guard controller.holdLanded(at: at) else { return }
            settle("Done")
        } else {
            settle("Failed: charging wasn't paused")
        }
        pauseSettle = nil
    }

    /// The control's name, with where a running pause holds.
    var pauseTitle: String {
        guard let at = controller.pausedAt else { return "Pause charging" }
        if simulation || macOSHoldsPause { return "Charging paused at \(at)%" }
        return controller.holdLanded(at: at) ? "Charging pauses at \(at)%" : "Pausing charging…"
    }

    /// Why the helper can't be replaced or removed while a pause holds macOS's limit: yours goes back
    /// through it. Nil when this helper couldn't put it back anyway.
    var pauseHelperBlocker: String? {
        guard !simulation, canHoldLimit else { return nil }
        if controller.pausedAt != nil { return "Resume charging first: your limit goes back through the helper." }
        if controller.heatHoldAt != nil {
            return "Heat protection is pausing the charge. Wait until the battery cools, or switch it off first."
        }
        if controller.macOSLimitLiftedFrom != nil, !limitPrefsOff { return "Your charge limit is being put back. Try again in a moment." }
        return nil
    }

    var pauseDetail: String {
        let lowest = SystemChargeLimit.settableRange.lowerBound
        guard controller.pausedAt == nil else {
            return "The Mac runs from the charger. Your \(controller.topUpActive ? "Top up goes on" : "\(controller.macOSLimitLiftedFrom ?? limitInForce)% limit comes back") when you resume, and the pause also ends when you unplug or quit Plateau."
        }
        return "Stop charging about where the battery is now, from \(lowest)%, \(Self.pauseLasts). The Mac runs from the charger. Plateau holds macOS's Charge Limit there and then puts yours back. While charging, it can take a few minutes to start."
    }

    /// Heat protection as it works here: on macOS's limit, or on the charger switch.
    var heatDetail: String {
        let floor = ChargeController.heatChargerFloor
        let how: String
        if (canHoldLimit && !limitPrefsOff) || !canUse(.discharge) {
            how = "Stop charging when the battery is warmer than the threshold, by holding macOS's Charge Limit at the charge until the battery has cooled, for at least 5 minutes. The Mac runs from the charger. Then your limit comes back, and charging gets at least 5 minutes before the next pause."
                + (canUse(.discharge) ? " Under \(SystemChargeLimit.settableRange.lowerBound)%, it switches the charger off for 5 minutes at a time instead, never to \(floor)% or below." : "")
        } else {
            how = "Stop charging when the battery is warmer than the threshold, by switching the charger off for 5 minutes at a time: the Mac runs from the battery, never to \(floor)% or below. The charger then stays on for at least 5 minutes, so the battery gets charge back between pauses; a load heavier than the charger can still bring the charge down."
        }
        return how + (snapshot?.temperatureC.map { String(format: " The battery is %.1f °C now.", $0) } ?? "")
    }

    /// The button: pauses or resumes; a refusal is said where the result shows.
    func togglePause() {
        if controller.pausedAt != nil { stopPause() } else if let why = startPause() { sayPauseRefused(why) }
    }

    func sayPauseRefused(_ why: String) { say("Charging wasn't paused: \(why.lowercasedFirst).") }

    /// What a pause ends with, in the question, the schedule's hint and the control's help.
    nonisolated static let pauseLasts = "until you resume it, unplug or quit Plateau"
}
