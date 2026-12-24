import Foundation

// What Plateau asks of the battery and the settings it keeps: the app's, so not in the helper's build.

public enum ControlMode: String, Codable, Sendable {
    case onBattery = "On battery"
    case charging = "Charging"
    case holding = "Holding at limit"
    case discharging = "Discharging"
    case topUp = "Topping up"
    case heatPaused = "Paused: too warm"
    case calibrating = "Calibrating"
    case pausedByUser = "Charging paused"
    case full = "Full"

    /// Display words. Raw values stay unchanged because they're saved and sent to the helper.
    public var displayTitle: String { self == .heatPaused ? "Too warm, paused" : rawValue }
}

/// What the controller wants the hardware to do. The backend decides whether it can.
public struct ControlOutput: Codable, Equatable, Sendable {
    public var allowCharging: Bool
    public var adapterEnabled: Bool
    public var preventSleep: Bool
    public var mode: ControlMode
    public var reason: String
    /// A pause: where macOS's Charge Limit is to be held for now, so charging stops there. Nil: no pause.
    public var limitHold: Int?

    public init(allowCharging: Bool, adapterEnabled: Bool,
                preventSleep: Bool = false, mode: ControlMode, reason: String, limitHold: Int? = nil) {
        self.allowCharging = allowCharging
        self.adapterEnabled = adapterEnabled
        self.preventSleep = preventSleep
        self.mode = mode
        self.reason = reason
        self.limitHold = limitHold
    }

    /// The Mac's own default behaviour.
    public static let passthrough = ControlOutput(allowCharging: true, adapterEnabled: true, mode: .charging, reason: "Default macOS behaviour")
}

public struct ChargeSettings: Codable, Equatable, Sendable {
    public static let limitRange = 20...100
    public static let temperatureBounds = 25.0...50.0

    public var chargeLimit: Int = 80 { didSet { chargeLimit = chargeLimit.clamped(to: Self.limitRange) } }
    public var automaticDischarge = false
    public var heatProtectionEnabled = false
    public var maxTemperatureC: Double = 35 { didSet { maxTemperatureC = min(max(maxTemperatureC, Self.temperatureBounds.lowerBound), Self.temperatureBounds.upperBound) } }
    /// Calibration discharge target.
    public var calibrationLowPercent: Int = 10

    public init() {}

    /// Tolerant decoding: a field missing from older saved settings takes its default instead of failing
    /// the whole decode (which would silently reset every setting), and values are clamped to their
    /// ranges (property observers don't run while decoding). Switches from before the pause key went
    /// (`sailingEnabled`, `sailingRange`, `stopChargingWhenSleeping`, `keepLimitWhenAppClosed`,
    /// `preventSleepUntilLimit`) are ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ChargeSettings.defaults
        chargeLimit = ((try? c.decodeIfPresent(Int.self, forKey: .chargeLimit)) ?? d.chargeLimit).clamped(to: Self.limitRange)
        automaticDischarge = (try? c.decodeIfPresent(Bool.self, forKey: .automaticDischarge)) ?? d.automaticDischarge
        heatProtectionEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .heatProtectionEnabled)) ?? d.heatProtectionEnabled
        maxTemperatureC = ((try? c.decodeIfPresent(Double.self, forKey: .maxTemperatureC)) ?? d.maxTemperatureC).clamped(to: Self.temperatureBounds)
        calibrationLowPercent = ((try? c.decodeIfPresent(Int.self, forKey: .calibrationLowPercent)) ?? d.calibrationLowPercent)
            .clamped(to: ChargeController.minimumDischargeTarget...50)
    }

    public static let defaults = ChargeSettings()
}
