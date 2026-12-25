import AppKit

/// The actions the popover's buttons and the menu-bar icon's right-click menu offer, and why one can't run.
extension AppModel {
    /// Why a feature that needs the helper can't run here, from its state: a sentence and a tile caption.
    func unavailableReason(_ id: FeatureID) -> (full: String, short: String) {
        // Which check it waits for, and how that check went (AppModel+FeatureGroups.swift).
        if let wait = featureWait(id) { return (wait.full(id), wait.short(id)) }
        switch feature(id)?.state {
        case .needsHelper?: return ("Needs Plateau's helper, which isn't installed or isn't answering", "Needs helper")
        case .writeDisabled?: return ("Off until it has passed its check on this Mac", "Off until checked")
        case .unsupported?: return ("This Mac doesn't have what this needs; Hardware & Safety says what's missing", "Not on this Mac")
        case let s?: return (feature(id)?.detail ?? s.displayTitle, s.displayTitle)
        case nil: return ("Not available", "Unavailable")
        }
    }

    /// Why Discharge can't run on this Mac or right now, whatever the charge.
    var dischargeUnavailable: (full: String, short: String)? {
        let name = FeatureID.discharge
        if readingLost { return Self.readingLostReason }
        if !canUse(name) { return unavailableReason(name) }
        // Not alongside a calibration, which would carry on regardless.
        if controller.calibration != nil { return ("Calibration is running; stop it first", "Calibrating") }
        if !effectivelyPluggedIn { return ("Plug in the charger to run from the battery while plugged in", "Plug in first") }
        return nil
    }

    /// Why Discharge can't start now: a full sentence and a caption short enough for a tile.
    var dischargeBlocker: (full: String, short: String)? {
        if let why = dischargeUnavailable { return why }
        if let why = helperBusy { return why }
        if let limit = macOSLoweringTo {
            return ("macOS is already bringing the battery down to its \(limit)% limit", "macOS is doing it")
        }
        if let p = snapshot?.percent {
            if p == limitInForce { return ("Already at the \(limitInForce)% limit", "At the limit") }
            if p < limitInForce { return ("Already below the \(limitInForce)% limit", "Below the limit") }
        }
        return nil
    }
    /// Why a discharge to `target`, rather than to the limit, can't start now.
    func dischargeBlocker(to target: Int) -> (full: String, short: String)? {
        if let why = dischargeUnavailable { return why }
        if let why = helperBusy { return why }
        if let p = snapshot?.percent, p <= target { return ("Already at or below \(target)%", "Battery at \(p)%") }
        return nil
    }
    var topUpBlocker: (full: String, short: String)? {
        if readingLost { return Self.readingLostReason }
        // The reason follows the feature's state and says which check it waits for.
        if !canUse(.topUp) { return unavailableReason(.topUp) }
        if controller.calibration != nil { return ("Calibration is running; stop it first", "Calibrating") }
        if !effectivelyPluggedIn { return ("Plug in the charger first", "Plug in first") }
        if !controller.topUpActive, let why = helperBusy { return why }
        return nil
    }

    enum QuickAction: Equatable { case discharge, stopDischarge, topUp, stopTopUp, calibrate, stopCalibration, pause, resume }
    struct QuickItem: Equatable {
        var title: String
        var action: QuickAction
        /// Why it can't run now; nil when it can.
        var disabledReason: String?
    }

    /// The battery actions offered right now, in the popover's order. Stopping is always possible.
    var quickItems: [QuickItem] {
        var items: [QuickItem] = []
        if controller.manualDischargeTarget != nil || automaticDischargeRunning {
            items.append(QuickItem(title: "Stop discharge", action: .stopDischarge))
        } else if !settings.automaticDischarge {
            items.append(QuickItem(title: "Discharge to \(limitInForce)%", action: .discharge, disabledReason: dischargeBlocker?.full))
        }
        items.append(controller.topUpActive ? QuickItem(title: "Stop top up", action: .stopTopUp)
                     : QuickItem(title: "Top up to 100%", action: .topUp, disabledReason: topUpBlocker?.full))
        items.append(controller.calibration != nil ? QuickItem(title: "Stop calibration", action: .stopCalibration)
                     : QuickItem(title: "Calibrate", action: .calibrate, disabledReason: calibrationBlocker?.full))
        items.append(controller.pausedAt != nil ? QuickItem(title: "Resume charging", action: .resume)
                     : QuickItem(title: "Pause charging", action: .pause, disabledReason: pauseBlocker?.full))
        return items
    }

    /// The Hardware & Safety row that explains why a quick action can't run, when the reason is that
    /// its feature can't be used on this Mac. Nil for a reason of the moment ("Plug in first", "At the
    /// limit", macOS's limit): that page has nothing to say about those.
    func explainingFeature(_ action: QuickAction) -> String? {
        guard let item = quickItems.first(where: { $0.action == action }), item.disabledReason != nil else { return nil }
        let name: FeatureID
        switch action {
        case .discharge: name = .discharge
        case .topUp: name = .topUp
        case .calibrate: name = .calibration
        case .pause: name = .pauseCharging
        case .stopDischarge, .stopTopUp, .stopCalibration, .resume: return nil
        }
        return canUse(name) ? nil : name.rawValue
    }

    enum TileOutcome: Equatable { case ran, explain(feature: String), nothing }

    /// A click on a popover tile: runs the action if it can run; otherwise says which Hardware & Safety
    /// row explains why (the view opens it), or nothing for a reason of the moment.
    func tap(_ action: QuickAction) -> TileOutcome {
        if let item = quickItems.first(where: { $0.action == action }), item.disabledReason == nil {
            run(action)
            return .ran
        }
        return explainingFeature(action).map { .explain(feature: $0) } ?? .nothing
    }

    /// Runs a quick action, unless it's one that can't run now.
    func run(_ action: QuickAction) {
        // A menu opened a moment ago can offer what's no longer possible: say why instead of nothing.
        guard let item = quickItems.first(where: { $0.action == action }) else { say("That isn't possible right now."); return }
        if let why = item.disabledReason { say(why); return }
        switch action {
        case .discharge: _ = startDischarge(to: limitInForce)
        case .stopDischarge: stopDischarge()
        case .topUp, .stopTopUp: toggleTopUp()
        case .calibrate: startCalibrationAfterConfirming()
        case .stopCalibration: stopCalibration()
        case .pause, .resume: togglePause()
        }
    }

    func startCalibration() {
        if let why = calibrationBlocker?.full { say("Calibration didn't start: \(why.lowercasedFirst)."); return }
        controller.startCalibration(now: currentDate(), lowTarget: settings.calibrationLowPercent); tick(advanceSimulation: false)
    }
    func stopCalibration() { controller.stopCalibration(); tick(advanceSimulation: false) }

    /// The words of the question asked before a calibration starts from a button or the menu.
    static let calibrationQuestion = "Start calibration?"
    static let calibrationExplanation = "Plateau charges to 100%, runs the battery down to 10%, charges to 100% again, then returns to your limit. It takes several hours and adds a full charge cycle of wear. Keep the Mac plugged in throughout."

    /// Calibration from a button or the right-click menu: hours long and a full cycle of wear, so it's
    /// confirmed first. (A link asks its own question; a scheduled run was set up on purpose.)
    func startCalibrationAfterConfirming() {
        if let why = calibrationBlocker?.full { say("Calibration didn't start: \(why.lowercasedFirst)."); return }
        let yes: Bool
        if let confirmCalibration { yes = confirmCalibration() }
        else if hooks != nil { yes = false }                 // tests that don't answer get "no"
        else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = Self.calibrationQuestion
            alert.informativeText = Self.calibrationExplanation
            alert.addButton(withTitle: "Start")
            alert.addButton(withTitle: "Cancel")
            yes = alert.runModal() == .alertFirstButtonReturn
        }
        if yes { startCalibration() }
    }

    /// Why a limit change from a link or a menu wouldn't take on this Mac: macOS's Charge Limit holds
    /// the battery and Plateau can't change it. Nil when it would take.
    var limitChangeBlocked: String? {
        guard limitHeldByMacOS && !canSetMacOSLimit else { return nil }
        return "The limit wasn't changed: macOS's Charge Limit (\(limitInForce)%) sets it on this Mac. Change it in System Settings → Battery → Charging."
    }
}
