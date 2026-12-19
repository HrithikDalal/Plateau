import Foundation
import IOKit
import IOKit.ps

/// Reads battery status from IOKit (no privileges needed).
/// Only a fixed whitelist of numeric fields is read: no serial numbers, device names or
/// charger identifiers ever leave this type.
public final class BatteryReader {
    private let smc: SMCAccess?
    public private(set) var probe: HardwareProbe

    public init(smc: SMCAccess?, probe: HardwareProbe) {
        self.smc = smc
        self.probe = probe
    }

    private static func int(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber else { return nil }
        return Int(truncatingIfNeeded: n.int64Value)   // Amperage can arrive as unsigned two's complement
    }

    private static func bool(_ value: Any?) -> Bool? { (value as? NSNumber)?.boolValue }

    public func read(now: Date = Date()) -> BatterySnapshot? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        // One copy of the whole property table, so every field comes from the same gauge refresh.
        // Reading keys one by one let a refresh land between "Amperage" and "UpdateTime": on the second
        // live run (2026-12-17) that paired the old current with the new refresh time.
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any] else { return nil }

        var adapterWatts: Double?
        if let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let w = Self.int(details[kIOPSPowerAdapterWattsKey]), w > 0 {
            adapterWatts = Double(w)   // only the wattage is kept
        }

        var temperature: Double?
        if let smc, !probe.temperatureKeys.isEmpty {
            let values = probe.temperatureKeys.compactMap { smc.readNumber($0) }.filter { $0 > 0 && $0 < 90 }
            if !values.isEmpty { temperature = values.reduce(0, +) / Double(values.count) }
        }

        return Self.snapshot(properties: properties, now: now, temperatureC: temperature, adapterWatts: adapterWatts,
                             systemPowerW: probe.systemPowerKey.flatMap { smc?.readNumber($0) },
                             adapterInputW: probe.adapterPowerKey.flatMap { smc?.readNumber($0) },
                             lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// Builds a snapshot from one copy of the battery's property table. Pure, so it can be tested with
    /// synthetic properties. Only the whitelisted numeric fields are read.
    static func snapshot(properties: [String: Any], now: Date, temperatureC: Double?, adapterWatts: Double?,
                         systemPowerW: Double?, adapterInputW: Double?, lowPowerMode: Bool) -> BatterySnapshot? {
        func prop(_ key: String) -> Any? { properties[key] }
        guard let percent = int(prop("CurrentCapacity")) else { return nil }
        let data = prop("BatteryData") as? [String: Any] ?? [:]
        let rawCurrent = int(data["AppleRawCurrentCapacity"])
        let rawMax = int(data["AppleRawMaxCapacity"])
        var hardwarePercent: Double?
        if let c = rawCurrent, let m = rawMax, m > 0 { hardwarePercent = Double(c) / Double(m) * 100 }

        func minutes(_ key: String) -> Int? {
            guard let v = int(prop(key)), v > 0, v < 65_535 else { return nil }
            return v
        }

        let plugged = bool(prop("ExternalConnected")) ?? false
        return BatterySnapshot(
            timestamp: now,
            percent: percent,
            hardwarePercent: hardwarePercent,
            isPluggedIn: plugged,
            isCharging: bool(prop("IsCharging")) ?? false,
            fullyCharged: bool(prop("FullyCharged")) ?? false,
            voltageMV: int(prop("Voltage")) ?? 0,
            amperageMA: int(prop("Amperage")) ?? 0,
            temperatureC: temperatureC,
            cycleCount: int(prop("CycleCount")),
            designCapacityMAh: int(data["DesignCapacity"]),
            fullChargeCapacityMAh: rawMax,
            adapterRatedWatts: plugged ? adapterWatts : nil,
            systemPowerW: systemPowerW,
            adapterInputW: plugged ? adapterInputW : nil,
            minutesToEmpty: plugged ? nil : minutes("AvgTimeToEmpty"),
            minutesToFull: minutes("AvgTimeToFull"),
            lowPowerMode: lowPowerMode,
            gaugeUpdatedAt: int(prop("UpdateTime")),
            filteredCapacityMAh: int(data["NominalChargeCapacity"]))
    }
}
