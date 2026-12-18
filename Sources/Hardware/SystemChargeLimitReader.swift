import Foundation

/// Runs `/usr/bin/pmset -g battlimit` (read-only, no privileges) and parses it.
/// Never changes anything: `-g` only reports. Bounded by a timeout so a hung pmset can't stall the app.
public enum SystemChargeLimitReader {
    public static func read(timeout: TimeInterval = 3) -> SystemChargeLimit {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = ["-g", "battlimit"]
        let out = Pipe()
        task.standardOutput = out
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return SystemChargeLimit(.unknown("couldn't run pmset")) }

        let done = DispatchSemaphore(value: 0)
        let output = OutputBox()
        DispatchQueue.global().async {
            output.set(out.fileHandleForReading.readDataToEndOfFile())
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            task.terminate()
            return SystemChargeLimit(.unknown("pmset timed out"))
        }
        let data = output.get()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return SystemChargeLimit(.unknown("pmset exited \(task.terminationStatus)")) }
        return SystemChargeLimit.parse(String(decoding: data, as: UTF8.self))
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
