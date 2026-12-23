import Foundation

/// The charger is rated for less than the Mac is drawing. The battery then covers the gap, so a Mac on
/// a weak charger can lose charge while plugged in. (After Aryan Jasala's rule on origin/main.)
///
/// The draw (the SMC's system power reading) jumps around, so a change of state has to hold for
/// `confirmAfter` before it counts, both ways: a brief spike doesn't warn, and a brief lull doesn't
/// clear a warning. Unplugging, Plateau holding the charger off, a different charger (another rating)
/// or a long gap (sleep, when the charger may have been swapped) clears it at once.
public struct WeakChargerWatch: Equatable, Sendable {
    public private(set) var active = false
    /// The rating the warning names, kept while it's active.
    public private(set) var ratedWatts: Double?
    /// The first reading of an unbroken run that disagrees with `active`.
    private var changeSince: Date?
    /// The previous call. A long gap (sleep) or a clock step breaks the run.
    private var lastUpdate: Date?
    /// The rating at the previous reading: a different one is a different charger.
    private var lastRating: Double?

    public static let confirmAfter: TimeInterval = 60
    /// The longest gap between readings that still counts as one run (the app reads every 2–20 s).
    public static let maxGap: TimeInterval = 30

    public init() {}

    /// - Parameters:
    ///   - adapterWatts: the charger's rated watts; nil when unplugged, unknown, or held off by Plateau.
    ///   - systemPowerW: the Mac's draw; nil when this Mac doesn't report it. A missing draw counts as
    ///     a draw within the rating, so nothing warns without it and a warning clears after a minute.
    @discardableResult
    public mutating func update(adapterWatts: Double?, systemPowerW: Double?, now: Date) -> Bool {
        defer { lastUpdate = now }
        if let last = lastUpdate {
            let gap = now.timeIntervalSince(last)
            if gap > Self.maxGap || gap < 0 { active = false; changeSince = nil }
        }
        guard let watts = adapterWatts, watts > 0 else {
            active = false
            ratedWatts = nil
            changeSince = nil
            lastRating = nil
            return false
        }
        if let previous = lastRating, previous != watts { active = false; changeSince = nil }
        lastRating = watts
        let overdraw = systemPowerW.map { $0 > watts } ?? false
        if overdraw == active {
            changeSince = nil
        } else {
            let start = changeSince ?? now
            changeSince = start
            if now.timeIntervalSince(start) >= Self.confirmAfter {
                active = overdraw
                changeSince = nil
            }
        }
        ratedWatts = active ? watts : nil
        return active
    }

    /// The line shown while it's active. It names the rating and no draw, so it doesn't change every reading.
    public static func notice(watts: Double) -> String {
        "This charger is rated \(Int(watts.rounded())) W, less than the Mac is drawing. The battery makes up the difference, so it may lose charge while plugged in. A higher-wattage charger fixes that."
    }
}
