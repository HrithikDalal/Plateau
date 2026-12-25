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
        // Samples dated ahead of now were taken while the clock was wrong: they don't hold this one back.
        let place = place(for: s.timestamp)
        if place > 0, s.timestamp.timeIntervalSince(samples[place - 1].timestamp) < interval { return false }
        samples.insert(HistorySample(s), at: place)
        let cutoff = s.timestamp.addingTimeInterval(-retention)
        if let firstKept = samples.firstIndex(where: { $0.timestamp >= cutoff }), firstKept > 0 {
            samples.removeFirst(firstKept)
        }
        return true
    }

    /// Adds samples saved apart from these; one that's already here isn't added twice.
    public mutating func merge(_ recent: [HistorySample]) {
        for s in recent {
            let place = place(for: s.timestamp)
            if place == 0 || samples[place - 1].timestamp != s.timestamp { samples.insert(s, at: place) }
        }
    }

    /// Where a sample taken then belongs: after every one that isn't later.
    private func place(for time: Date) -> Int { (samples.lastIndex { $0.timestamp <= time }).map { $0 + 1 } ?? 0 }

    public func window(_ seconds: TimeInterval, endingAt end: Date) -> [HistorySample] {
        let start = end.addingTimeInterval(-seconds)
        return samples.filter { $0.timestamp >= start && $0.timestamp <= end }
    }
}
