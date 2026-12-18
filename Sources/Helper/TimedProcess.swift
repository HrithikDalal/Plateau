import Foundation
import Darwin

/// Runs a fixed program with a time limit, so a stuck one can't hold up the daemon.
enum TimedProcess {
    enum Failure: Error, CustomStringConvertible, Equatable {
        case timedOut(String, TimeInterval)

        var description: String {
            switch self {
            case .timedOut(let path, let limit):
                return "\((path as NSString).lastPathComponent) didn't finish within \(String(format: "%.1f", limit)) s and was stopped"
            }
        }
    }

    /// Returns the exit status. Past `timeout` the program gets SIGTERM, then SIGKILL half a second
    /// later, and this throws `timedOut`. Output is discarded.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        guard done.wait(timeout: .now() + timeout) == .timedOut else { return p.terminationStatus }
        p.terminate()
        if done.wait(timeout: .now() + 0.5) == .timedOut {
            kill(p.processIdentifier, SIGKILL)
            _ = done.wait(timeout: .now() + 0.5)
        }
        throw Failure.timedOut(path, timeout)
    }
}

/// A clock that only moves forward, whatever happens to the wall clock, and keeps counting while the
/// Mac sleeps. The daemon's heartbeat uses it, so setting the clock back can't keep a change in force
/// longer than `HelperIPC.heartbeatTimeout` after the app goes quiet.
enum MonotonicClock {
    static func now() -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9)
    }
}

/// The daemon's time limits, kept here so the tests can check them (the daemon itself isn't compiled
/// into the tests).
enum HelperDaemonLimits {
    /// How long the app waits for a reply (`HelperClient.send`'s default).
    static let clientTimeout = 2
    /// Under `clientTimeout`, so the app gets "pmset didn't finish" rather than a timeout.
    static let pmsetTimeout: TimeInterval = 1.5
}
