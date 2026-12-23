import Foundation

/// Pauses charging when the battery is too warm, with a fixed hold window so charging
/// doesn't flap on and off around the threshold:
/// - above threshold → pause for `window`;
/// - after the window, still above → pause another `window`;
/// - after the window, cooled down → charge for at least `window`, even if it warms again.
public struct HeatProtection: Codable, Equatable, Sendable {
    public enum Phase: Codable, Equatable, Sendable {
        case idle
        case paused(until: Date)
        case forcedCharging(until: Date)
    }

    public var phase: Phase = .idle
    public var window: TimeInterval = 5 * 60

    public init(window: TimeInterval = 5 * 60) { self.window = window }

    /// Returns true when charging should be paused for heat.
    /// - Parameter extendWhileHot: after a window, a battery still above the threshold gets another
    ///   window. False on the charger switch, where a pause runs the Mac from the battery: there a window
    ///   is always followed by a charging window, so the battery gets charge back between pauses (a load
    ///   heavier than the charger can still bring it down, to the floor at most).
    public mutating func shouldPause(temperature: Double?, threshold: Double, enabled: Bool, now: Date,
                                     extendWhileHot: Bool = true) -> Bool {
        guard enabled else {
            // Off, or unable to act for a moment (the app passes that as off: no reply from the helper, the
            // first reading after a relaunch). A pause ends, and the charging window that follows any pause
            // still holds, so such a moment can't start the next pause early.
            if case .paused = phase { phase = .forcedCharging(until: now.addingTimeInterval(window)) }
            return false
        }
        dropImplausible(now: now)
        // A missing reading (one failed SMC read) keeps a pause that hasn't ended.
        guard let t = temperature else { return isPaused(at: now) }
        switch phase {
        case .paused(let until):
            if now < until { return true }
            if extendWhileHot && t > threshold { phase = .paused(until: now.addingTimeInterval(window)); return true }
            phase = .forcedCharging(until: now.addingTimeInterval(window))
            return false
        case .forcedCharging(let until):
            if now < until { return false }
            phase = .idle
            return shouldPause(temperature: t, threshold: threshold, enabled: enabled, now: now,
                               extendWhileHot: extendWhileHot)
        case .idle:
            if t > threshold { phase = .paused(until: now.addingTimeInterval(window)); return true }
            return false
        }
    }

    /// True while a pause's window hasn't ended (and isn't dated implausibly far ahead).
    public func isPaused(at now: Date) -> Bool {
        if case .paused(let u) = phase { return now < u && u.timeIntervalSince(now) <= window }
        return false
    }

    /// A pause, or the charging window after it, is running. A pause counts until it has become that
    /// window (`endPauseIfOver`), however long ago it ended: the window still follows it.
    public func isRunning(at now: Date) -> Bool {
        switch phase {
        case .paused: return true
        case .forcedCharging(let u): return now < u && u.timeIntervalSince(now) <= window
        case .idle: return false
        }
    }

    /// A pause that has ended becomes a charging window. On the charger switch the battery reads as not
    /// charging while the charger is off, so this can't wait for the next heat check to see it.
    public mutating func endPauseIfOver(now: Date) {
        dropImplausible(now: now)
        if case .paused(let u) = phase, now >= u { phase = .forcedCharging(until: now.addingTimeInterval(window)) }
    }

    /// A phase dated more than one window ahead means the clock was set back: start over.
    private mutating func dropImplausible(now: Date) {
        switch phase {
        case .paused(let u), .forcedCharging(let u): if u.timeIntervalSince(now) > window { phase = .idle }
        case .idle: break
        }
    }

    public var pausedUntil: Date? { if case .paused(let u) = phase { return u }; return nil }
}
