import Foundation

/// Runs `/usr/bin/pmset -g battlimit` (read-only, no privileges) and parses it.
/// Never changes anything: `-g` only reports. Bounded by a timeout so a hung pmset can't stall the app.
public enum SystemChargeLimitReader {
    public static func read(timeout: TimeInterval = 3) -> SystemChargeLimit {
        switch PmsetReport.run(["-g", "battlimit"], timeout: timeout) {
        case .success(let text): return SystemChargeLimit.parse(text)
        case .failure(let why): return SystemChargeLimit(.unknown(why.reason))
        }
    }
}

/// Runs `/usr/bin/pmset -g custom` (read-only) for macOS's Energy Mode per power source.
public enum EnergyModeReader {
    public static func read(timeout: TimeInterval = 3) -> EnergyModeReading? {
        guard case .success(let text) = PmsetReport.run(["-g", "custom"], timeout: timeout) else { return nil }
        return EnergyModeReading.parse(text)
    }
}

/// Runs `/usr/bin/pmset` with report-only arguments (`-g ...`), bounded by a timeout.
public enum PmsetReport {
    public struct Failure: Error { public let reason: String }

    public static func run(_ arguments: [String], timeout: TimeInterval) -> Result<String, Failure> {
        // Report-only: never anything that changes a setting.
        guard arguments.first == "-g" else { return .failure(Failure(reason: "not a report")) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = arguments
        let out = Pipe()
        task.standardOutput = out
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return .failure(Failure(reason: "couldn't run pmset")) }

        let done = DispatchSemaphore(value: 0)
        let output = OutputBox()
        DispatchQueue.global().async {
            output.set(out.fileHandleForReading.readDataToEndOfFile())
            // After a timeout Foundation can keep `task`, and with it this pipe, for good.
            try? out.fileHandleForReading.close()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            task.terminate()
            return .failure(Failure(reason: "pmset timed out"))
        }
        let data = output.get()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return .failure(Failure(reason: "pmset exited \(task.terminationStatus)")) }
        return .success(String(decoding: data, as: UTF8.self))
    }
}

/// What the reading thread collected; locked, since after a timeout it may still finish while
/// nobody is waiting.
private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}
