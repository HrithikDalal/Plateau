import Foundation

/// Automatic Low Power Mode: what to do on the charger, on battery, and on battery below a level.
///
/// Rules act only when the situation changes (plugging in, unplugging, crossing the low level), never on
/// every reading and not on the first reading after launch or turning them on, so a change made by hand
/// in System Settings or Control Centre is left alone until the next change of situation. The switch itself needs the helper with Low Power Mode allowed in its
/// policy (off by default); in the simulator it drives the pretend battery.
public struct LowPowerRules: Codable, Equatable, Sendable {
    public enum Action: String, Codable, CaseIterable, Sendable {
        case leave, turnOn, turnOff
        public var title: String {
            switch self {
            case .leave: return "Leave"
            case .turnOn: return "On"
            case .turnOff: return "Off"
            }
        }
        var wanted: Bool? { self == .leave ? nil : self == .turnOn }
    }

    public enum Situation: String, Codable, Sendable { case charger, battery, batteryLow }

    public static let lowPercentRange = 5...50

    public var enabled = false
    public var onCharger: Action = .turnOff
    public var onBattery: Action = .leave
    /// On battery at or below this level, turn Low Power Mode on. Nil: no low-level rule.
    public var lowPercent: Int? = 20

    public init() {}

    /// Tolerant decoding, as for `ChargeSettings`: missing fields take defaults, the level is clamped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LowPowerRules()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        onCharger = (try? c.decodeIfPresent(Action.self, forKey: .onCharger)).flatMap { $0 } ?? d.onCharger
        onBattery = (try? c.decodeIfPresent(Action.self, forKey: .onBattery)).flatMap { $0 } ?? d.onBattery
        lowPercent = (c.contains(.lowPercent) ? try c.decodeIfPresent(Int.self, forKey: .lowPercent) : d.lowPercent)?
            .clamped(to: Self.lowPercentRange)
    }

    public func situation(pluggedIn: Bool, percent: Int) -> Situation {
        if pluggedIn { return .charger }
        if let low = lowPercent, percent <= low { return .batteryLow }
        return .battery
    }

    /// The Low Power Mode state the rules want in `situation`, or nil to leave it as it is.
    public func wanted(in situation: Situation) -> Bool? {
        switch situation {
        case .charger: return onCharger.wanted
        case .battery: return onBattery.wanted
        case .batteryLow: return true
        }
    }
}

/// One Low Power Mode change, for one power source. macOS keeps the setting per source, so a change
/// made for the charger leaves the battery's alone and the other way round.
public struct LowPowerChange: Equatable, Sendable {
    public var on: Bool
    public var source: PowerSourceScope
    public init(_ on: Bool, _ source: PowerSourceScope) { self.on = on; self.source = source }
}

/// Remembers the last situation, so rules fire only on a change of situation, and whether the
/// low-battery rule turned the battery's Low Power Mode on.
public struct LowPowerRuleEngine: Equatable, Sendable {
    public private(set) var lastSituation: LowPowerRules.Situation?
    /// The low-battery rule turned the battery's setting on. That setting outlives the charge (macOS
    /// keeps it for the next time on battery), so it is turned off again at the next plug-in, or when
    /// the battery rises above the low level unplugged. A setting the user made is never undone.
    public private(set) var lowRuleTurnedOn = false

    public init() {}

    /// Returns the changes to make now, battery first; empty for none.
    /// - Parameters:
    ///   - pluggedIn: the charger is connected as far as Plateau can tell (counting a charger Plateau has
    ///     switched off as connected, so Plateau's own discharge doesn't trigger the on-battery rule).
    ///   - current: Low Power Mode right now, for the source in use.
    public mutating func step(_ rules: LowPowerRules, pluggedIn: Bool, percent: Int, current: Bool) -> [LowPowerChange] {
        guard rules.enabled else { lastSituation = nil; lowRuleTurnedOn = false; return [] }
        let now = rules.situation(pluggedIn: pluggedIn, percent: percent)
        // The first reading (after launch, turning the rules on, or the helper connecting) only records
        // the situation: it isn't a change, so a state set by hand is left alone.
        guard let last = lastSituation else { lastSituation = now; return [] }
        lastSituation = now
        guard now != last else { return [] }
        var changes: [LowPowerChange] = []
        switch now {
        case .batteryLow:
            if !current { changes.append(LowPowerChange(true, .battery)); lowRuleTurnedOn = true }
        case .battery:
            // Unplugged above the low level, or risen above it unplugged.
            if let want = rules.wanted(in: .battery) {
                if want != current { changes.append(LowPowerChange(want, .battery)) }
            } else if lowRuleTurnedOn, last == .batteryLow, current {
                changes.append(LowPowerChange(false, .battery))
            }
            lowRuleTurnedOn = false
        case .charger:
            // Put back the battery's setting first, then the charger rule.
            if lowRuleTurnedOn, rules.wanted(in: .battery) != true { changes.append(LowPowerChange(false, .battery)) }
            lowRuleTurnedOn = false
            if let want = rules.wanted(in: .charger), want != current { changes.append(LowPowerChange(want, .charger)) }
        }
        return changes
    }
}
