import Foundation

/// Keeps a failure that repeats every watchdog tick from filling the helper's log, which macOS doesn't
/// rotate. A line identical to one written less than `interval` ago is held back and counted; the next
/// time it is written, the count goes with it. Different lines are never held back.
struct RepeatLimiter {
    static let defaultInterval: TimeInterval = 300

    var interval: TimeInterval = RepeatLimiter.defaultInterval
    private var seen: [String: (last: Date, held: Int)] = [:]

    /// The line to write now, or nil to hold it back.
    mutating func admit(_ line: String, now: Date) -> String? {
        if let s = seen[line], now.timeIntervalSince(s.last) < interval, now >= s.last {
            seen[line] = (s.last, s.held + 1)
            return nil
        }
        let held = seen[line]?.held ?? 0
        seen[line] = (now, 0)
        if seen.count > 64 { seen = seen.filter { now.timeIntervalSince($0.value.last) < interval } }
        return held > 0 ? "\(line) (repeated \(held) more times since it was last logged)" : line
    }
}
