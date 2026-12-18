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

/// Remembers the last situation, so rules fire only on a change of situation.
public struct LowPowerRuleEngine: Equatable, Sendable {
    public private(set) var lastSituation: LowPowerRules.Situation?

    public init() {}

    /// Returns the Low Power Mode state to switch to now, or nil for no change.
    /// - Parameters:
    ///   - pluggedIn: the charger is connected as far as Plateau can tell (counting a charger Plateau has
    ///     switched off as connected, so Plateau's own discharge doesn't trigger the on-battery rule).
    ///   - current: Low Power Mode right now.
    public mutating func step(_ rules: LowPowerRules, pluggedIn: Bool, percent: Int, current: Bool) -> Bool? {
        guard rules.enabled else { lastSituation = nil; return nil }
        let now = rules.situation(pluggedIn: pluggedIn, percent: percent)
        // The first reading (after launch, turning the rules on, or the helper connecting) only records
        // the situation: it isn't a change, so a state set by hand is left alone.
        guard let last = lastSituation else { lastSituation = now; return nil }
        lastSituation = now
        guard now != last, let want = rules.wanted(in: now), want != current else { return nil }
        return want
    }
}
