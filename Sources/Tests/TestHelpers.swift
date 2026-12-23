import Foundation

/// A mutable value closures can share.
final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

/// A count several threads can add to.
final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

final class Counter { var n = 0 }

final class LogBox { var lines: [String] = [] }

/// An in-memory stand-in for UserDefaults: nothing is written to disk.
final class MemoryStateStore: StateStore {
    var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

/// Runs work the model queued on the main queue (rule-driven changes are sent on the next turn).
/// Suspending lets the main queue run them: a test running on it can't spin the run loop for that.
@MainActor func drainMain() async { try? await Task.sleep(nanoseconds: 50_000_000) }
