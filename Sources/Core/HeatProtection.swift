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
    public mutating func shouldPause(temperature: Double?, threshold: Double, enabled: Bool, now: Date) -> Bool {
        guard enabled, let t = temperature else { phase = .idle; return false }
        switch phase {
        case .paused(let until):
            if now < until { return true }
            if t > threshold { phase = .paused(until: now.addingTimeInterval(window)); return true }
            phase = .forcedCharging(until: now.addingTimeInterval(window))
            return false
        case .forcedCharging(let until):
            if now < until { return false }
            phase = .idle
            return shouldPause(temperature: t, threshold: threshold, enabled: enabled, now: now)
        case .idle:
            if t > threshold { phase = .paused(until: now.addingTimeInterval(window)); return true }
            return false
        }
    }

    public var pausedUntil: Date? { if case .paused(let u) = phase { return u }; return nil }
}
