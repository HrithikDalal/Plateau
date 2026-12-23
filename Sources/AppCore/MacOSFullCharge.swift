import Foundation

/// macOS charging past its own Charge Limit on purpose. It does this for a periodic full charge (about
/// every few weeks, by reports; `batt`'s maintainer saw powerd log a limit suspension for it) and when
/// "Charge to Full Now" is chosen. Plateau can't read which one it is without root, only the behaviour:
/// plugged in and charging above macOS's limit for a minute, with nothing of Plateau's own explaining it.
///
/// Once seen it stays until the charger is unplugged or the battery is back at or below the limit, so a
/// battery that macOS has charged to 100% is still explained after the charging stops.
public struct MacOSFullChargeWatch: Equatable, Sendable {
    /// The first reading of an unbroken run charging past the limit.
    public private(set) var since: Date?
    public private(set) var active = false

    /// A run must last this long before it counts, so one odd reading isn't taken for it.
    public static let confirmAfter: TimeInterval = 60

    public init() {}

    /// - Parameters:
    ///   - macOSLimit: the limit macOS is holding, when the limit on this Mac is macOS's. Nil: no such limit.
    ///   - plateauExplains: Plateau itself lifted or changed macOS's limit (Top up, calibration, a change
    ///     still waiting to show) or has the charger switched off, so charging past the limit is its own doing.
    /// - Returns: whether macOS is (or has been, since the last unplug) charging past its limit.
    @discardableResult
    public mutating func update(macOSLimit: Int?, percent: Int, pluggedIn: Bool, charging: Bool,
                                plateauExplains: Bool, now: Date) -> Bool {
        guard let limit = macOSLimit, limit < 100, pluggedIn, !plateauExplains else {
            since = nil
            active = false
            return false
        }
        if active {
            if percent <= limit { since = nil; active = false }
            else if !charging { since = nil }
            else if since == nil { since = now }
            return active
        }
        if charging && percent > limit {
            let start = since ?? now
            since = start
            if now.timeIntervalSince(start) >= Self.confirmAfter { active = true }
        } else {
            since = nil
        }
        return active
    }

    /// Charging past the limit right now, confirmed or not yet: automatic discharge waits from the first
    /// such reading, so it never undoes macOS's full charge in the minute before it's confirmed.
    public var chargingPastLimit: Bool { since != nil }

    /// The plain-words explanation shown while it's active.
    public static func notice(limit: Int, charging: Bool) -> String {
        let what = charging ? "macOS is charging past its \(limit)% Charge Limit, to 100%."
                            : "macOS charged past its \(limit)% Charge Limit."
        return what + " It does this every few weeks for a full charge that keeps its battery readings accurate, or when Charge to Full Now is chosen in the battery menu. Once the battery comes back down, macOS holds \(limit)% again on its own. Plateau's automatic discharge waits while macOS is charging."
    }
}
