import Foundation

/// macOS's Energy Mode for one power source, as `pmset` numbers it (`pmset -g custom` shows `powermode`
/// per source on this Mac: 0 on battery, 2 on the charger, 2026-12-20). Setting it with
/// `pmset -b|-c powermode N` is NOT in this Mac's `pmset` manual page, so the write is unverified.
public enum EnergyMode: Int, Codable, CaseIterable, Sendable {
    case automatic = 0, low = 1, high = 2

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .low: return "Low Power"
        case .high: return "High Power"
        }
    }
}

/// macOS's Energy Mode per power source, read from `pmset -g custom` (read-only, no privileges).
/// A source whose section or `powermode` line is missing, or holds an unknown number, is nil.
public struct EnergyModeReading: Equatable, Sendable {
    public var battery: EnergyMode?
    public var charger: EnergyMode?
    /// macOS's own Low Power flag per source (the report's `lowpowermode 0|1` line). nil: no such line.
    /// Plateau switches Low Power Mode as Energy Mode's Low Power (`powermode 1`); the Energy Mode check
    /// notes whether this flag follows it.
    public var batteryLowPowerFlag: Bool?
    public var chargerLowPowerFlag: Bool?
    /// This Mac has no `powermode`, only `lowpowermode`: Low Power on or off, no High Power (seen on a
    /// MacBook Air, Mac16,13, macOS 26.6). The modes above then come from that flag.
    public var onlyLowPower = false
    /// At least one source's mode was read, so `onlyLowPower` says something about this Mac.
    public var namesAMode: Bool { battery != nil || charger != nil }

    public init(battery: EnergyMode? = nil, charger: EnergyMode? = nil) {
        self.battery = battery
        self.charger = charger
    }

    public func mode(for scope: PowerSourceScope) -> EnergyMode? { scope == .battery ? battery : charger }
    public func lowPowerFlag(for scope: PowerSourceScope) -> Bool? { scope == .battery ? batteryLowPowerFlag : chargerLowPowerFlag }

    /// Sections start with "Battery Power:" or "AC Power:" (other sources, a UPS say, are ignored);
    /// within one, the first `powermode N` line counts, and the first `lowpowermode 0|1` line.
    public static func parse(_ text: String) -> EnergyModeReading {
        var reading = EnergyModeReading()
        var section: PowerSourceScope?
        var seen: Set<String> = []
        var sawPowerMode = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasSuffix(":") {
                switch line {
                case "Battery Power:": section = .battery
                case "AC Power:": section = .charger
                default: section = nil
                }
                continue
            }
            guard let scope = section else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2, let n = Int(parts[1]) else { continue }
            if parts[0] == "lowpowermode", n == 0 || n == 1 {
                let key = scope == .battery ? "bf" : "cf"
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                if scope == .battery { reading.batteryLowPowerFlag = n == 1 } else { reading.chargerLowPowerFlag = n == 1 }
                continue
            }
            guard parts[0] == "powermode" else { continue }
            sawPowerMode = true
            let key = scope == .battery ? "b" : "c"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            let mode = EnergyMode(rawValue: n)
            if scope == .battery { reading.battery = mode } else { reading.charger = mode }
        }
        // Only when no source has a `powermode` line: beside one, `lowpowermode` is just the flag.
        if !sawPowerMode, reading.batteryLowPowerFlag != nil || reading.chargerLowPowerFlag != nil {
            reading.onlyLowPower = true
            reading.battery = reading.batteryLowPowerFlag.map { $0 ? .low : .automatic }
            reading.charger = reading.chargerLowPowerFlag.map { $0 ? .low : .automatic }
        }
        return reading
    }
}

extension PowerSourceScope {
    /// `pmset`'s arguments for an Energy Mode change: always one named source, never every source.
    /// `onlyLowPower`: this Mac has only `lowpowermode` (`EnergyModeReading.onlyLowPower`); nil for High
    /// Power, which it doesn't have.
    public static func pmsetArguments(energyMode: EnergyMode, scope: PowerSourceScope, onlyLowPower: Bool = false) -> [String]? {
        let source = scope == .battery ? "-b" : "-c"
        guard onlyLowPower else { return [source, "powermode", String(energyMode.rawValue)] }
        return energyMode == .high ? nil : [source, "lowpowermode", energyMode == .low ? "1" : "0"]
    }
}
