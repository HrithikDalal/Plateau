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

extension Comparable {
    func clamped(to r: ClosedRange<Self>) -> Self { min(max(self, r.lowerBound), r.upperBound) }
}
