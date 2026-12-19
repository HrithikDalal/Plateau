import Foundation

/// One reading of the battery. Only numeric status fields: no serial numbers or charger identifiers.
public struct BatterySnapshot: Codable, Equatable, Sendable {
    public var timestamp: Date
    /// macOS-displayed percentage (0–100).
    public var percent: Int
    /// Battery-gauge percentage (raw remaining ÷ raw full), if available.
    public var hardwarePercent: Double?
    public var isPluggedIn: Bool
    public var isCharging: Bool
    public var fullyCharged: Bool
    public var voltageMV: Int
    /// Positive while charging, negative while discharging.
    public var amperageMA: Int
    public var temperatureC: Double?
    public var cycleCount: Int?
    public var designCapacityMAh: Int?
    public var fullChargeCapacityMAh: Int?
    /// The gauge's filtered full-charge capacity (`NominalChargeCapacity`): smoothed and adjusted to
    /// standard conditions, so it moves only as the battery wears. `fullChargeCapacityMAh` is the raw one.
    public var filteredCapacityMAh: Int?
    public var adapterRatedWatts: Double?
    /// System (whole Mac) power draw in watts from SMC telemetry, if available.
    public var systemPowerW: Double?
    /// Adapter input power in watts from SMC telemetry, if available.
    public var adapterInputW: Double?
    public var minutesToEmpty: Int?
    public var minutesToFull: Int?
    public var lowPowerMode: Bool
    /// When the battery gauge last refreshed its readings (seconds since 1970, the gauge's UpdateTime).
    /// The gauge refreshes about once a minute, so `amperageMA` can be up to a minute old.
    public var gaugeUpdatedAt: Int?

    public init(timestamp: Date = Date(), percent: Int, hardwarePercent: Double? = nil,
                isPluggedIn: Bool, isCharging: Bool, fullyCharged: Bool = false,
                voltageMV: Int = 12_000, amperageMA: Int = 0, temperatureC: Double? = nil,
                cycleCount: Int? = nil, designCapacityMAh: Int? = nil, fullChargeCapacityMAh: Int? = nil,
                adapterRatedWatts: Double? = nil, systemPowerW: Double? = nil, adapterInputW: Double? = nil,
                minutesToEmpty: Int? = nil, minutesToFull: Int? = nil, lowPowerMode: Bool = false,
                gaugeUpdatedAt: Int? = nil, filteredCapacityMAh: Int? = nil) {
        self.timestamp = timestamp
        self.percent = percent
        self.hardwarePercent = hardwarePercent
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.fullyCharged = fullyCharged
        self.voltageMV = voltageMV
        self.amperageMA = amperageMA
        self.temperatureC = temperatureC
        self.cycleCount = cycleCount
        self.designCapacityMAh = designCapacityMAh
        self.fullChargeCapacityMAh = fullChargeCapacityMAh
        self.adapterRatedWatts = adapterRatedWatts
        self.systemPowerW = systemPowerW
        self.adapterInputW = adapterInputW
        self.minutesToEmpty = minutesToEmpty
        self.minutesToFull = minutesToFull
        self.lowPowerMode = lowPowerMode
        self.gaugeUpdatedAt = gaugeUpdatedAt
        self.filteredCapacityMAh = filteredCapacityMAh
    }

    /// Battery power in watts: positive = into the battery, negative = out of it.
    public var batteryPowerW: Double { Double(voltageMV) * Double(amperageMA) / 1_000_000 }

    /// Maximum capacity as a percentage of design capacity.
    public var healthPercent: Double? {
        guard let full = fullChargeCapacityMAh, let design = designCapacityMAh, design > 0 else { return nil }
        return Double(full) / Double(design) * 100
    }

    /// The filtered full-charge capacity as a percentage of design capacity.
    public var filteredHealthPercent: Double? {
        guard let f = filteredCapacityMAh, let design = designCapacityMAh, design > 0 else { return nil }
        return Double(f) / Double(design) * 100
    }

    /// What the info button beside Maximum capacity says, with the latest numbers. A number the battery
    /// didn't report is left out of the sentence, never shown as 0.
    public func rawCapacityExplanation(locale: Locale = .current) -> String {
        "How much charge the battery can hold right now, as its chip estimates it"
            + Self.mAh(fullChargeCapacityMAh, design: designCapacityMAh, locale: locale)
            + ". It moves with temperature, load and the chip's re-learning, so expect it to drift a percent"
            + " or two. Watch the trend over months, not single readings."
    }

    /// What the info button beside the filtered figure says, with the latest numbers.
    public func filteredCapacityExplanation(locale: Locale = .current) -> String {
        "The same estimate, smoothed and adjusted to standard conditions"
            + Self.mAh(filteredCapacityMAh, design: designCapacityMAh, locale: locale)
            + ". It moves far less, mostly as the battery wears, so it's the steadier measure of health. macOS's own"
            + " figure is based on a similar measure and may differ slightly."
    }

    private static func mAh(_ value: Int?, design: Int?, locale: Locale) -> String {
        let n = { (v: Int) in v.formatted(.number.locale(locale)) }
        switch (value, design) {
        case let (v?, d?) where d > 0: return ": \(n(v)) mAh, against \(n(d)) mAh when new"
        case let (v?, _): return ": \(n(v)) mAh"
        default: return ""
        }
    }

    /// Battery considered full for calibration purposes.
    public var isFull: Bool { percent >= 100 && (fullyCharged || (isPluggedIn && amperageMA <= 50)) }
}

public enum LEDState: String, Codable, Sendable { case system, off, green, orange }

public enum ControlMode: String, Codable, Sendable {
    case onBattery = "On battery"
    case charging = "Charging"
    case holding = "Holding at limit"
    case sailing = "Sailing"
    case discharging = "Discharging"
    case topUp = "Topping up"
    case heatPaused = "Paused: too warm"
    case calibrating = "Calibrating"
    case sleepPaused = "Paused for sleep"
    case pausedByUser = "Charging paused"
    case full = "Full"

    /// Display words. Raw values stay unchanged because they're saved and sent to the helper.
    public var displayTitle: String { self == .heatPaused ? "Too warm, paused" : rawValue }
}

/// What the controller wants the hardware to do. The backend decides whether it can.
public struct ControlOutput: Codable, Equatable, Sendable {
    public var allowCharging: Bool
    public var adapterEnabled: Bool
    public var led: LEDState
    public var preventSleep: Bool
    public var mode: ControlMode
    public var reason: String

    public init(allowCharging: Bool, adapterEnabled: Bool, led: LEDState = .system,
                preventSleep: Bool = false, mode: ControlMode, reason: String) {
        self.allowCharging = allowCharging
        self.adapterEnabled = adapterEnabled
        self.led = led
        self.preventSleep = preventSleep
        self.mode = mode
        self.reason = reason
    }

    /// The Mac's own default behaviour.
    public static let passthrough = ControlOutput(allowCharging: true, adapterEnabled: true, mode: .charging, reason: "Default macOS behaviour")
}

public struct ChargeSettings: Codable, Equatable, Sendable {
    public static let limitRange = 20...100
    public static let sailingRangeBounds = 1...20
    public static let temperatureBounds = 25.0...50.0

    public var chargeLimit: Int = 80 { didSet { chargeLimit = chargeLimit.clamped(to: Self.limitRange) } }
    public var sailingEnabled = false
    public var sailingRange: Int = 5 { didSet { sailingRange = sailingRange.clamped(to: Self.sailingRangeBounds) } }
    public var automaticDischarge = false
    public var heatProtectionEnabled = false
    public var maxTemperatureC: Double = 35 { didSet { maxTemperatureC = min(max(maxTemperatureC, Self.temperatureBounds.lowerBound), Self.temperatureBounds.upperBound) } }
    public var stopChargingWhenSleeping = false
    public var keepLimitWhenAppClosed = false
    public var preventSleepUntilLimit = false
    public var magsafeIndicatesLimit = false
    /// Calibration discharge target.
    public var calibrationLowPercent: Int = 10

    public init() {}

    /// Tolerant decoding: a field missing from older saved settings takes its default instead of failing
    /// the whole decode (which would silently reset every setting), and values are clamped to their
    /// ranges (property observers don't run while decoding).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ChargeSettings.defaults
        chargeLimit = (try c.decodeIfPresent(Int.self, forKey: .chargeLimit) ?? d.chargeLimit).clamped(to: Self.limitRange)
        sailingEnabled = try c.decodeIfPresent(Bool.self, forKey: .sailingEnabled) ?? d.sailingEnabled
        sailingRange = (try c.decodeIfPresent(Int.self, forKey: .sailingRange) ?? d.sailingRange).clamped(to: Self.sailingRangeBounds)
        automaticDischarge = try c.decodeIfPresent(Bool.self, forKey: .automaticDischarge) ?? d.automaticDischarge
        heatProtectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .heatProtectionEnabled) ?? d.heatProtectionEnabled
        maxTemperatureC = (try c.decodeIfPresent(Double.self, forKey: .maxTemperatureC) ?? d.maxTemperatureC).clamped(to: Self.temperatureBounds)
        stopChargingWhenSleeping = try c.decodeIfPresent(Bool.self, forKey: .stopChargingWhenSleeping) ?? d.stopChargingWhenSleeping
        keepLimitWhenAppClosed = try c.decodeIfPresent(Bool.self, forKey: .keepLimitWhenAppClosed) ?? d.keepLimitWhenAppClosed
        preventSleepUntilLimit = try c.decodeIfPresent(Bool.self, forKey: .preventSleepUntilLimit) ?? d.preventSleepUntilLimit
        magsafeIndicatesLimit = try c.decodeIfPresent(Bool.self, forKey: .magsafeIndicatesLimit) ?? d.magsafeIndicatesLimit
        calibrationLowPercent = (try c.decodeIfPresent(Int.self, forKey: .calibrationLowPercent) ?? d.calibrationLowPercent)
            .clamped(to: ChargeController.minimumDischargeTarget...50)
    }

    public static let defaults = ChargeSettings()

    /// Lower bound at which charging resumes while sailing.
    public var sailingFloor: Int { sailingEnabled ? max(0, chargeLimit - sailingRange) : chargeLimit }
}

extension Comparable {
    func clamped(to r: ClosedRange<Self>) -> Self { min(max(self, r.lowerBound), r.upperBound) }
}
