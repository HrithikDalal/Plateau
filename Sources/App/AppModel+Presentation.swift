import Foundation

/// What the screens show, worked out from the model's state. Kept apart from the views (and compiled
/// into the tests) so the decisions behind the chip, the gauge and the switches can be tested.
extension AppModel {
    /// What the battery is physically doing, in the terms `StatusLine` uses.
    var physical: StatusLine.Physical? {
        guard let s = snapshot else { return nil }
        return .init(percent: s.percent, pluggedIn: effectivelyPluggedIn,
                     charging: s.isCharging || s.amperageMA > 50,
                     drawingOnBattery: s.amperageMA < -100 && (s.isPluggedIn || chargerHeldOff))
    }

    /// Plateau's mode is carried out and visibly true right now. The chip, the gauge colour and the
    /// reason line all follow this one decision.
    var requestedIsTrue: Bool {
        guard isEnforced else { return false }
        guard let p = physical else { return true }
        return StatusLine.matches(requested.mode, limit: limitInForce, physical: p)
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
        return requestedIsTrue ? requested.reason : StatusLine.describe(p, limit: limitInForce)
    }

    /// The limits the gauge, stepper and VoiceOver may offer right now.
    var limitInputRange: ClosedRange<Int> { LimitInput.range(macOSLimit: canSetMacOSLimit) }
    var limitInputStep: Int { LimitInput.step(macOSLimit: canSetMacOSLimit) }

    /// The switch shows a feature's setting only while the feature can run here; otherwise it shows off.
    /// Display only: the saved setting is kept for when the feature becomes available.
    func shownOn(_ value: Bool, feature name: String) -> Bool { value && canUse(name) }
}
