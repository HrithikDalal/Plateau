import Foundation

/// Keep the Mac awake for a while: the timing and wording, free of IOKit so it can be tested.
/// The app turns `assertion` into a standard macOS power assertion (the same mechanism as `caffeinate`),
/// only when it runs in normal mode, and releases it when the hold ends or Plateau quits.
/// It is deliberately not saved: a hold never outlives the app session that started it.
public struct SleepControl: Equatable, Sendable {
    public enum Duration: String, CaseIterable, Identifiable, Sendable {
        case minutes30, hour1, hours3, untilTurnedOff

        public var id: String { rawValue }
        public var seconds: TimeInterval? {
            switch self {
            case .minutes30: return 30 * 60
            case .hour1: return 3600
            case .hours3: return 3 * 3600
            case .untilTurnedOff: return nil
            }
        }
        public var title: String {
            switch self {
            case .minutes30: return "30 minutes"
            case .hour1: return "1 hour"
            case .hours3: return "3 hours"
            case .untilTurnedOff: return "Until turned off"
            }
        }
        /// Minutes for `plateau://awake/<minutes>` links.
        public init?(minutes: Int) {
            switch minutes {
            case 30: self = .minutes30
            case 60: self = .hour1
            case 180: self = .hours3
            default: return nil
            }
        }
    }

    /// What the app should hold: nothing, the system awake (the display may sleep), or the display on too.
    public enum Assertion: Equatable, Sendable { case none, system, display }

    public private(set) var isOn = false
    public private(set) var endsAt: Date?
    private var length: TimeInterval?
    /// Keep the display on as well, not just the system.
    public var keepDisplayOn = false

    public init() {}

    public mutating func start(_ duration: Duration, now: Date) {
        isOn = true
        length = duration.seconds
        endsAt = duration.seconds.map { now.addingTimeInterval($0) }
    }

    public mutating func stop() {
        isOn = false
        endsAt = nil
    }

    /// Ends the hold if its time is up. Returns true if it ended just now.
    @discardableResult
    public mutating func expire(now: Date) -> Bool {
        guard isOn, let end = endsAt else { return false }
        // A clock set back doesn't stretch it.
        if let length, end.timeIntervalSince(now) > length { endsAt = now.addingTimeInterval(length) }
        guard now >= end else { return false }
        stop()
        return true
    }

    public func remaining(now: Date) -> TimeInterval? {
        guard isOn, let end = endsAt else { return nil }
        return max(0, end.timeIntervalSince(now))
    }

    public var assertion: Assertion { !isOn ? .none : (keepDisplayOn ? .display : .system) }

    /// Plain words for the current state, e.g. "Off" or "Awake, 25 min left".
    public func status(now: Date) -> String {
        guard isOn else { return "Off" }
        guard let left = remaining(now: now) else { return "Awake until turned off" }
        let minutes = max(1, Int((left / 60).rounded(.up)))
        let h = minutes / 60, m = minutes % 60
        let text = h == 0 ? "\(m) min" : (m == 0 ? "\(h) h" : "\(h) h \(m) min")
        return "Awake, \(text) left"
    }
}
