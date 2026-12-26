import Foundation

/// macOS's own Charge Limit bringing the battery down to it. App-side (not in Core), so the helper's
/// code, and with it its checksum, doesn't change for a change to what the screens say.
enum MacOSLowering {
    /// Charger input at or below this is "the charger is giving almost nothing" (0.2 W was read while it did).
    static let chargerIdleW = 2.0

    /// macOS brings the battery down to a limit lowered below the charge by running the Mac from it, with
    /// the charger giving almost nothing (Mac16,7: 0.2 W). Needs the charger's input reading: without it a
    /// weak charger looks the same, so this says false.
    /// - Parameter plateauChargerOff: Plateau has the charger switched off, or may still have.
    static func isHappening(_ p: StatusLine.Physical, macOSLimit: Int?, chargerInputW: Double?, plateauChargerOff: Bool) -> Bool {
        guard let limit = macOSLimit, let watts = chargerInputW, !plateauChargerOff else { return false }
        return p.pluggedIn && p.drawingOnBattery && p.percent > limit && watts <= chargerIdleW
    }

    /// The readout under the percentage while it happens.
    static func line(limit: Int, compact: Bool) -> String {
        compact ? "Plugged in, on battery until \(limit)%" : "Plugged in, macOS runs the Mac on battery until its \(limit)% limit"
    }
}

/// What the screens show, worked out from the model's state. Kept apart from the views (and compiled
/// into the tests) so the decisions behind the chip, the gauge and the switches can be tested.
extension AppModel {
    /// What the battery is physically doing, in the terms `StatusLine` uses.
    var physical: StatusLine.Physical? {
        guard let s = snapshot else { return nil }
        let heldOff = chargerHeldOff || chargerMayStillBeOff
        return .init(percent: s.percent, pluggedIn: effectivelyPluggedIn || chargerMayStillBeOff,
                     charging: s.chargingNow,
                     drawingOnBattery: s.amperageMA < -100 && (s.isPluggedIn || heldOff))
    }

    /// Plateau's mode is carried out and visibly true right now. The chip, the gauge colour and the
    /// reason line all follow this one decision.
    var requestedIsTrue: Bool {
        guard isEnforced else { return false }
        guard let p = physical else { return true }
        // A heat pause on the charger switch runs the Mac from the battery on purpose, and `isEnforced` has
        // the helper's word that the charger is off: taken as given, like a discharge.
        if requested.mode == .heatPaused && !requested.adapterEnabled { return true }
        return StatusLine.matches(requested.mode, limit: limitInForce, physical: p)
    }

    /// The power-flow diagram draws the charger as on unless the helper has confirmed it off: what Plateau
    /// asked for isn't what happened when a write fails or the helper refuses.
    var powerFlowChargerOn: Bool { !chargerShownOff }

    /// What the views draw as switched off: the helper's confirmation, except when Plateau has asked for
    /// the charger back and the reading shows it charging the battery. That reading confirms it is on,
    /// whatever the unanswered reply says.
    /// A reading taken after the charger was asked back that shows it plugged in and the battery not
    /// draining confirms it too: the usual case, a discharge ending at the limit with the battery resting.
    /// Only a reading from after the ask: an older one may predate the charger going off.
    var chargerShownOff: Bool {
        guard chargerHeldOff || chargerMayStillBeOff else { return false }
        if requested.adapterEnabled, let s = snapshot, s.isPluggedIn {
            if s.chargingNow { return false }
            if let asked = chargerOnAskedAt, s.timestamp > asked, s.amperageMA > -100 { return false }
        }
        return true
    }

    /// Plateau has asked for the charger back on and the helper hasn't confirmed it yet: in a link error
    /// that can last up to the watchdog's bound, with the charger perhaps already on. Shown as asked,
    /// neither as switched off nor as on.
    var chargerReturnAsked: Bool {
        chargerShownOff && requested.adapterEnabled && chargerReturnOverdue && (simulation || lastSentAsksChargerOn)
    }

    /// The gauge's limit mark is drawn solid (holding). Not while the battery charges above the limit:
    /// solid means happening, and the limit plainly isn't holding then.
    var limitMarkHolds: Bool {
        guard isEnforced else { return false }
        guard let s = snapshot else { return true }
        return !(s.chargingNow && s.percent > limitInForce)
    }

    /// What the battery is doing when Plateau's own mode isn't what's happening. Worded so it claims
    /// nothing about who caused it: "Not charging", not "Charging paused".
    enum Observed: Equatable {
        case onBattery, charging, notCharging
        /// Plugged in, but the charger can't cover the Mac (a weak charger), or something else is drawing
        /// on the battery. Not a discharge Plateau started.
        case batteryAssisting
        /// Plugged in, above macOS's own limit, and macOS is running the Mac on battery down to it
        /// (`MacOSLowering.isHappening`). Not a discharge Plateau started, and not a weak charger.
        case comingDown(to: Int)

        var title: String {
            switch self {
            case .onBattery: return "On battery"
            case .charging: return "Charging"
            case .notCharging: return "Not charging"
            case .batteryAssisting: return "Battery assisting"
            case .comingDown(let limit): return "Coming down to \(limit)%"
            }
        }
    }

    /// macOS's limit while macOS is bringing the battery down to it, else nil.
    var macOSLoweringTo: Int? {
        guard limitHeldByMacOS, let p = physical, let s = snapshot else { return nil }
        // While Plateau has the limit changed for a while, macOS follows that one, not the user's.
        let limit = controller.macOSLimitLiftedFrom != nil ? macOSLimit ?? limitInForce : limitInForce
        let lowering = MacOSLowering.isHappening(p, macOSLimit: limit, chargerInputW: s.adapterInputW,
                                                plateauChargerOff: chargerShownOff || chargerMayStillBeOff)
        return lowering ? limit : nil
    }

    /// nil while Plateau's mode is true (or nothing has been read yet).
    var observed: Observed? {
        guard !requestedIsTrue, let p = physical else { return nil }
        if !p.pluggedIn { return .onBattery }
        if p.drawingOnBattery { return macOSLoweringTo.map { .comingDown(to: $0) } ?? .batteryAssisting }
        return p.charging ? .charging : .notCharging
    }

    /// The readout under the percentage already says the battery is powering the Mac.
    var readoutSaysDrawingOnBattery: Bool {
        switch observed {
        case .batteryAssisting?, .comingDown?: return true
        default: return false
        }
    }

    /// The status chip's words when it's enforced (otherwise the chip says "Not enforced").
    var statusTitle: String { observed?.title ?? displayMode.displayTitle }

    /// The menu-bar item for VoiceOver. Its icon shows what the battery does even while nothing is enforced,
    /// and its text may be a time or a power, so both are said.
    var menuBarSpoken: String {
        if readingLost && !isPureSimulation { return "Plateau, battery unreadable" }
        return Spoken.menuBar(percent: snapshot?.percent,
                              state: snapshot == nil ? nil : (isEnforced ? statusTitle : "\(statusTitle), not enforced"),
                              shown: menuBarStyle.spoken(for: snapshot, toFullMeaningful: timeToFullMeaningful),
                              simulated: isPureSimulation)
    }

    /// macOS's time to 100% means something only when the battery is headed there: no lower limit,
    /// Top up, calibration's charge, or a limit nothing holds (the battery charges past it).
    var timeToFullMeaningful: Bool {
        limitInForce >= 100 || requested.mode == .topUp || requested.mode == .calibrating
            || !(canUse(.chargeLimit) || limitHeldByMacOS)
    }

    /// The mode to show: Plateau's when it's enforced and true, otherwise what the battery is physically doing.
    var displayMode: ControlMode {
        if requestedIsTrue { return requested.mode }
        guard let p = physical else { return requested.mode }
        return StatusLine.physicalMode(p)
    }

    /// True in the simulator proper (not the renderer's preview of this Mac).
    var isPureSimulation: Bool { simulation && previewProbe == nil }

    /// The one-line "why" under the gauge. Plateau's reason when it's carried out and true; otherwise
    /// what the battery is really doing next to the limit (the notice says why it isn't enforced).
    var reasonLine: String {
        guard let p = physical else { return requested.reason }
        if pauseOnItsWay, let hold = limitHold { return "Charging pauses at \(hold)%" }
        if limitSwitchedOff, !controller.topUpActive, [.charging, .full].contains(requested.mode) {
            return "macOS's Charge Limit is off, so the battery charges to 100%"
        }
        // Nothing holds a limit here: the right-click menu names none either.
        if nothingHoldsALimit, [.charging, .holding, .full].contains(requested.mode) {
            if p.charging { return "Charging to 100%" }
            if p.pluggedIn && !p.drawingOnBattery { return "Plugged in, not charging" }
        }
        return requestedIsTrue ? requested.reason : StatusLine.describe(p, limit: limitInForce)
    }

    /// The reason line, unless it would only repeat the readout above it (on battery, or the battery
    /// helping a weak charger: the readout already says so, and the limit has nothing to add).
    /// Plateau's own "On battery" mode counts too: it's true on battery, so `observed` is nil there.
    var reasonLineUnderGauge: String? {
        if calibrationWaitsForCharger { return requested.reason }
        if physical?.pluggedIn == false || readoutSaysDrawingOnBattery { return nil }
        // No limit to measure against: charging heads for 100%, and "not charging" is in the readout.
        if nothingHoldsALimit { return physical?.charging == true ? "Charging to 100%" : nil }
        return reasonLine
    }

    /// A calibration's charge step on battery: nothing happens until the Mac is plugged in.
    var calibrationWaitsForCharger: Bool {
        requested.mode == .calibrating && requested.adapterEnabled && !controller.sleepPending && !effectivelyPluggedIn
    }

    /// Only calibration asks the Mac to stay awake, while it's carried out and can make progress.
    var mayKeepAwake: Bool {
        launchMode == .normal && !simulation && requested.preventSleep && isEnforced && canUse(.calibration)
    }

    /// Whether the gauge marks a limit. Not while nothing holds one (macOS's limit off, and Plateau
    /// can't set it): a "Limit 80%" mark would sit beside "Charge limit: Off".
    var gaugeShowsLimit: Bool { !nothingHoldsALimit }

    /// The limit the charts draw, by the same rule as the gauge; nil draws none.
    var chartLimit: Int? { gaugeShowsLimit ? limitInForce : nil }

    /// The limits the gauge, stepper and VoiceOver may offer right now.
    var limitInputRange: ClosedRange<Int> { LimitInput.range(macOSLimit: canSetMacOSLimit) }
    var limitInputStep: Int { LimitInput.step(macOSLimit: canSetMacOSLimit) }

    /// The switch shows a feature's setting only while the feature can run here; otherwise it shows off.
    /// Display only: the saved setting is kept for when the feature becomes available.
    func shownOn(_ value: Bool, feature id: FeatureID) -> Bool { value && canUse(id) }
}

/// Which way energy moves through the battery, for the gauge's drifting highlight.
enum GaugeFlow: Equatable { case none, into, outOf }

extension AppModel {
    /// The status chip is solid while something is happening right now (charging, a discharge, Top up,
    /// calibration, a heat pause); resting states (holding, on battery, paused) keep the tint.
    /// Never solid when Plateau's intent isn't enforced: that chip is dashed.
    var statusIsActive: Bool {
        guard isEnforced, !calibrationWaitsForCharger else { return false }
        switch observed {
        case .charging?: return true
        case nil: return [.charging, .topUp, .discharging, .heatPaused, .calibrating].contains(displayMode)
        default: return false
        }
    }

    /// The battery charging (whoever started it) flows in; a discharge Plateau runs flows out. Ordinary
    /// use on battery doesn't move, so the gauge is still most of the time.
    var gaugeFlow: GaugeFlow {
        guard let s = snapshot else { return .none }
        if s.chargingNow && physical?.drawingOnBattery != true { return .into }
        if isEnforced, observed == nil, displayMode == .discharging { return .outOf }
        return .none
    }
}
