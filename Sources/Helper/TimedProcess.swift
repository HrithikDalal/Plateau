import Foundation
import Darwin

/// Runs a fixed program with a time limit, so a stuck one can't hold up the daemon.
enum TimedProcess {
    enum Failure: Error, CustomStringConvertible, Equatable {
        case timedOut(String, TimeInterval)
        /// `capture` only: the program wrote more than the limit, and was stopped.
        case outputTooLarge(String, Int)

        var description: String {
            switch self {
            case .timedOut(let path, let limit):
                return "\((path as NSString).lastPathComponent) didn't finish within \(String(format: "%.1f", limit)) s and was stopped"
            case .outputTooLarge(let path, let limit):
                return "\((path as NSString).lastPathComponent) wrote more than \(limit) bytes and was stopped"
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
        stop(p, done)
        throw Failure.timedOut(path, timeout)
    }

    /// SIGTERM, then SIGKILL half a second later.
    private static func stop(_ p: Process, _ done: DispatchSemaphore) {
        p.terminate()
        if done.wait(timeout: .now() + 0.5) == .timedOut {
            kill(p.processIdentifier, SIGKILL)
            _ = done.wait(timeout: .now() + 0.5)
        }
    }

    /// Like `run`, but keeps standard output, at most `limit` bytes of it. Output is read as it comes
    /// (a full pipe would stall the program), on this thread, with `poll` against the same deadline, so
    /// nothing here can wait past `timeout`. Past the limit or the deadline the program is stopped and
    /// this throws. Standard error is discarded.
    static func capture(_ path: String, _ arguments: [String], timeout: TimeInterval, limit: Int) throws -> (status: Int32, output: Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        let fd = pipe.fileHandleForReading.fileDescriptor
        let deadline = Date().addingTimeInterval(timeout)
        var output = Data()
        var failure: Failure?
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { failure = .timedOut(path, timeout); break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(min(left, 1) * 1000) + 1)
            if ready < 0 { if errno == EINTR { continue } else { break } }
            if ready == 0 { continue }
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR || errno == EAGAIN { continue } else { break } }
            if n == 0 { break }                                    // the program closed its output
            output.append(contentsOf: buffer[0..<n])
            if output.count > limit { failure = .outputTooLarge(path, limit); break }
        }
        if failure == nil, done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .timedOut {
            failure = .timedOut(path, timeout)
        }
        if let failure {
            stop(p, done)
            throw failure
        }
        return (p.terminationStatus, output)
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
