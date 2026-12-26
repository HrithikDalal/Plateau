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

/// Samples taken one after the other, without a hole: what a chart may join with a line.
public struct SampleRun: Identifiable, Equatable, Sendable {
    public let id: Int
    public var samples: [HistorySample]
    /// One reading with a hole on both sides (a sleeping Mac wakes for a moment): a dot, since no line shows it.
    public var isLone: Bool { samples.count == 1 }
}

extension Array where Element == HistorySample {
    /// A hole longer than this (the Mac slept, Plateau was closed, nothing could be read) isn't drawn over:
    /// a line across it would show readings nobody took. A few missed samples are.
    public static var longestJoinedGap: TimeInterval { 5 * 60 }

    /// The samples cut at every hole. Expects them in time order, as `BatteryHistory` keeps them.
    public var runs: [SampleRun] {
        var out: [SampleRun] = []
        for s in self {
            if let last = out.last?.samples.last, s.timestamp.timeIntervalSince(last.timestamp) <= Self.longestJoinedGap {
                out[out.count - 1].samples.append(s)
            } else {
                out.append(SampleRun(id: out.count, samples: [s]))
            }
        }
        return out
    }

    /// The runs a chart of `range` draws. A week is ten times more readings than the chart has room for, and
    /// drawing them all holds the app for half a second: of each short stretch only the lowest and the highest
    /// of each value stay, so every peak still shows.
    public func lines(over range: TimeInterval, of values: (HistorySample) -> Double...) -> [SampleRun] {
        let slot = range / 600
        guard slot > 300 else { return runs }
        return runs.map { run in
            var kept: [HistorySample] = [], from = 0
            let all = run.samples
            while from < all.count {
                let number = (all[from].timestamp.timeIntervalSinceReferenceDate / slot).rounded(.down)
                let to = all[from...].firstIndex { ($0.timestamp.timeIntervalSinceReferenceDate / slot).rounded(.down) != number } ?? all.count
                var keep: Set<Int> = from == 0 ? [0] : []
                if to == all.count { keep.insert(to - 1) }
                for value in values {
                    if let low = (from..<to).min(by: { value(all[$0]) < value(all[$1]) }) { keep.insert(low) }
                    if let high = (from..<to).max(by: { value(all[$0]) < value(all[$1]) }) { keep.insert(high) }
                }
                kept += keep.sorted().map { all[$0] }
                from = to
            }
            return SampleRun(id: run.id, samples: kept)
        }
    }
}

/// The Maximum capacity chart's axis: whole percentages, two or more clear of the readings, with a whole
/// one in the middle. It stops at 100% unless the battery holds more than its design capacity, as new ones do.
public enum CapacityAxis {
    public static func range(_ health: [Double]) -> ClosedRange<Double> {
        let least = health.min() ?? 90, most = health.max() ?? 95
        var lo = (least - 2).rounded(.down)
        let hi = most > 100 ? (most + 2).rounded(.up) : min(100, (most + 2).rounded(.up))
        if (hi - lo).truncatingRemainder(dividingBy: 2) != 0 { lo -= 1 }
        return lo...hi
    }
}
