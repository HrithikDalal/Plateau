import Foundation

public struct HistorySample: Codable, Equatable, Identifiable, Sendable {
    public var id: Date { timestamp }
    public var timestamp: Date
    public var percent: Int
    public var temperatureC: Double?
    public var batteryPowerW: Double
    public var systemPowerW: Double?
    public var healthPercent: Double?
    public var cycleCount: Int?
    public var pluggedIn: Bool

    public init(_ s: BatterySnapshot) {
        timestamp = s.timestamp
        percent = s.percent
        temperatureC = s.temperatureC
        batteryPowerW = s.batteryPowerW
        systemPowerW = s.systemPowerW
        healthPercent = s.healthPercent
        cycleCount = s.cycleCount
        pluggedIn = s.isPluggedIn
    }
}

/// Bounded, downsampled history: at most one sample per `interval`, kept for `retention`.
public struct BatteryHistory: Codable, Equatable, Sendable {
    public private(set) var samples: [HistorySample] = []
    public var interval: TimeInterval
    public var retention: TimeInterval

    public init(interval: TimeInterval = 60, retention: TimeInterval = 7 * 86_400) {
        self.interval = interval
        self.retention = retention
    }

    /// Returns true if the sample was stored.
    @discardableResult
    public mutating func record(_ s: BatterySnapshot) -> Bool {
        if let last = samples.last, s.timestamp.timeIntervalSince(last.timestamp) < interval { return false }
        samples.append(HistorySample(s))
        let cutoff = s.timestamp.addingTimeInterval(-retention)
        if let firstKept = samples.firstIndex(where: { $0.timestamp >= cutoff }), firstKept > 0 {
            samples.removeFirst(firstKept)
        }
        return true
    }

    public func window(_ seconds: TimeInterval, endingAt end: Date) -> [HistorySample] {
        let start = end.addingTimeInterval(-seconds)
        return samples.filter { $0.timestamp >= start && $0.timestamp <= end }
    }
}
