import Foundation

/// The one-line "why" under the gauge, in plain words. Pure, so every state can be tested.
public enum StatusLine {
    /// What the battery is physically doing, for the reason line.
    public struct Physical: Equatable, Sendable {
        public var percent: Int
        /// Plugged in, or Plateau has the charger switched off (macOS may then call it unplugged).
        public var pluggedIn: Bool
        public var charging: Bool
        /// Plugged in but the battery is powering the Mac.
        public var drawingOnBattery: Bool

        public init(percent: Int, pluggedIn: Bool, charging: Bool, drawingOnBattery: Bool) {
            self.percent = percent
            self.pluggedIn = pluggedIn
            self.charging = charging
            self.drawingOnBattery = drawingOnBattery
        }
    }

    /// - Parameters:
    ///   - requested: Plateau's own reason for what it asked for (`ControlOutput.reason`).
    ///   - mode: what Plateau asked for.
    ///   - enforced: whether that is being carried out on this Mac (by Plateau or by macOS's own limit).
    ///   - limit: the limit in force.
    /// Plateau's reason is shown only when it's carried out and true right now. Otherwise the line says
    /// what the battery is really doing next to the limit, and leaves the "why not" to the notice.
    public static func reason(requested: String, mode: ControlMode, enforced: Bool, limit: Int, physical p: Physical) -> String {
        if enforced && matches(mode, limit: limit, physical: p) { return requested }
        return describe(p, limit: limit)
    }

    /// Whether Plateau's mode is what the battery is visibly doing. It can be enforced and still not match:
    /// macOS's limit holds 80% while the battery sits at 85% ("holding at the limit" would be false), or
    /// Plateau allows charging below the limit but macOS hasn't resumed yet ("charging" would be false).
    /// Discharge and calibration are confirmed by the helper (or the simulator) and taken as given.
    public static func matches(_ mode: ControlMode, limit: Int, physical p: Physical) -> Bool {
        switch mode {
        case .discharging, .calibrating, .full: return true
        case .onBattery: return !p.pluggedIn
        case .charging, .topUp: return p.pluggedIn && p.charging
        case .holding: return p.pluggedIn && !p.charging && !p.drawingOnBattery && p.percent <= limit
        case .heatPaused, .pausedByUser: return p.pluggedIn && !p.charging && !p.drawingOnBattery
        }
    }

    /// The mode that describes what the battery is physically doing, for the chip and gauge colour when
    /// Plateau's own mode isn't true right now.
    public static func physicalMode(_ p: Physical) -> ControlMode {
        if !p.pluggedIn { return .onBattery }
        if p.drawingOnBattery { return .discharging }
        return p.charging ? .charging : .pausedByUser
    }

    /// What the battery is doing, relative to the limit.
    public static func describe(_ p: Physical, limit: Int) -> String {
        if !p.pluggedIn { return "On battery" }
        if p.drawingOnBattery { return "Plugged in, the battery is powering the Mac" }
        if p.charging {
            if limit >= 100 { return "Charging to 100%" }
            return p.percent < limit ? "Charging toward the \(limit)% limit" : "Charging past the \(limit)% limit"
        }
        if p.percent > limit { return "Above the \(limit)% limit, not charging" }
        if p.percent == limit { return "At the \(limit)% limit, not charging" }
        return "Below the \(limit)% limit, not charging"
    }
}

/// Which limits the gauge and VoiceOver may offer: only what can actually be set in this state.
public enum LimitInput {
    /// What Plateau sets macOS's own Charge Limit to, in steps of 5: the range the helper accepts.
    public static let macOSRange = SystemChargeLimit.settableRange

    /// - Parameter macOSLimit: the limit is macOS's (settable through the helper).
    public static func range(macOSLimit: Bool) -> ClosedRange<Int> { macOSLimit ? macOSRange : ChargeSettings.limitRange }
    public static func step(macOSLimit: Bool) -> Int { macOSLimit ? 5 : 1 }

    /// A dragged or typed value, rounded to the step and kept inside the range.
    public static func snap(_ value: Double, range: ClosedRange<Int>, step: Int) -> Int {
        // Into the range first: a link can hold a number too big to convert, which would stop the app.
        let value = value.clamped(to: Double(range.lowerBound)...Double(range.upperBound))
        let stepped = Int((value / Double(step)).rounded()) * step
        return min(max(stepped, range.lowerBound), range.upperBound)
    }
}
