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
            let key = scope == .battery ? "b" : "c"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            let mode = EnergyMode(rawValue: n)
            if scope == .battery { reading.battery = mode } else { reading.charger = mode }
        }
        return reading
    }
}

extension PowerSourceScope {
    /// `pmset`'s arguments for an Energy Mode change: always one named source, never every source.
    public static func pmsetArguments(energyMode: EnergyMode, scope: PowerSourceScope) -> [String] {
        [scope == .battery ? "-b" : "-c", "powermode", String(energyMode.rawValue)]
    }
}

/// High Power Mode rules: on the charger, High Power while the charger is rated at least
/// `minimumChargerWatts` and the battery is cooler than `maxBatteryTemperatureC`; otherwise Automatic.
/// On battery the battery's own setting is left alone.
///
/// Like `LowPowerRules`, they act only when the situation changes (plugging in, a charger of a different
/// class, the temperature crossing the threshold), never on every reading and not on the first reading
/// after launch or turning them on, so a mode chosen by hand stays until the next change of situation.
/// The switch needs the helper with `powerMode` allowed in its policy (off by default).
public struct EnergyModeRules: Codable, Equatable, Sendable {
    public static let wattChoices = [60, 90, 140]
    public static let temperatureRange = 30...45
    /// Once the battery reaches the threshold it counts as too warm until it is this far below it, so a
    /// reading hovering at the threshold doesn't flip the mode (a root write each time) on every tick.
    /// A battery that hasn't reached the threshold is simply "below it": plugging in at 39 °C with a
    /// 40 °C threshold gives High Power.
    public static let hysteresisC: Double = 2

    public var enabled = false
    public var minimumChargerWatts = 90
    public var maxBatteryTemperatureC = 40

    public init() {}

    /// Tolerant decoding, as for `LowPowerRules`: missing fields take defaults, values are brought into range.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EnergyModeRules()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)).flatMap { $0 } ?? d.enabled
        let watts = (try? c.decodeIfPresent(Int.self, forKey: .minimumChargerWatts)).flatMap { $0 } ?? d.minimumChargerWatts
        minimumChargerWatts = Self.wattChoices.min { abs($0 - watts) < abs($1 - watts) } ?? d.minimumChargerWatts
        maxBatteryTemperatureC = ((try? c.decodeIfPresent(Int.self, forKey: .maxBatteryTemperatureC)).flatMap { $0 } ?? d.maxBatteryTemperatureC)
            .clamped(to: Self.temperatureRange)
    }

    public enum Situation: Equatable, Sendable { case battery, chargerHigh, chargerAutomatic }
}

/// One Energy Mode change, for one power source.
public struct EnergyModeChange: Equatable, Sendable {
    public var mode: EnergyMode
    public var source: PowerSourceScope
    public init(_ mode: EnergyMode, _ source: PowerSourceScope) { self.mode = mode; self.source = source }
}

/// Remembers the last situation, so the rules fire only on a change of it.
public struct EnergyModeRuleEngine: Equatable, Sendable {
    public private(set) var lastSituation: EnergyModeRules.Situation?
    /// Set when the battery reaches the threshold, cleared only once it is `hysteresisC` below it.
    public private(set) var tooWarm = false

    public init() {}

    /// Returns the change to make now, if any.
    /// - Parameters:
    ///   - pluggedIn: the charger is connected as far as Plateau can tell (one Plateau switched off counts).
    ///   - adapterWatts: the charger's rating (nil: not reported, as while Plateau holds it off). Nothing is
    ///     decided on the charger without it: the last situation stands.
    ///   - temperatureC: the battery's temperature (nil: unknown). Unknown never turns High Power on; on
    ///     the charger it keeps the last situation rather than flipping it.
    public mutating func step(_ rules: EnergyModeRules, pluggedIn: Bool, adapterWatts: Double?, temperatureC: Double?) -> [EnergyModeChange] {
        guard rules.enabled else { lastSituation = nil; tooWarm = false; return [] }
        if let t = temperatureC {
            let threshold = Double(rules.maxBatteryTemperatureC)
            if t >= threshold { tooWarm = true } else if t < threshold - EnergyModeRules.hysteresisC { tooWarm = false }
        }
        let now: EnergyModeRules.Situation
        if !pluggedIn {
            now = .battery
        } else if let watts = adapterWatts {
            let onCharger = lastSituation == .chargerHigh || lastSituation == .chargerAutomatic
            if watts < Double(rules.minimumChargerWatts) {
                now = .chargerAutomatic
            } else if temperatureC != nil {
                now = tooWarm ? .chargerAutomatic : .chargerHigh
            } else if onCharger, let last = lastSituation {
                now = last
            } else {
                now = .chargerAutomatic
            }
        } else {
            return []
        }
        // The first reading (after launch, or turning the rules on) only records the situation.
        guard let last = lastSituation else { lastSituation = now; return [] }
        lastSituation = now
        guard now != last else { return [] }
        switch now {
        case .battery: return []
        case .chargerHigh: return [EnergyModeChange(.high, .charger)]
        case .chargerAutomatic: return [EnergyModeChange(.automatic, .charger)]
        }
    }
}
