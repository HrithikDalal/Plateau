import Foundation

/// Power by component from `/usr/bin/powermetrics` (root only; read-only). The helper runs it at that
/// absolute path with these fixed arguments and nothing else, with a time limit and an output cap, at
/// most once every `minInterval`, and only while the policy's `powerMetrics` switch is on.
///
/// The output format has NOT been checked on this Mac (powermetrics needs root). The parser is written
/// from what powermetrics is known to print elsewhere and reads what it recognises, leaving the rest nil.
/// Before the switch is turned on, one supervised run checks it (docs/HANDOFF-NEXT.md, helper-next):
///     sudo /usr/bin/powermetrics -n 1 -i 1000 -s cpu_power,gpu_power -f plist
enum PowerMetrics {
    static let path = "/usr/bin/powermetrics"
    /// One sample (`-n 1`) over one second (`-i 1000`), the CPU and GPU power samplers only, as a
    /// property list. A one-second window also makes an energy figure in mJ read the same as mW.
    static let arguments = ["-n", "1", "-i", "1000", "-s", "cpu_power,gpu_power", "-f", "plist"]
    /// The sample takes about a second; anything much longer is a stuck run.
    static let timeout: TimeInterval = 5
    /// A sample of these two samplers is some kilobytes; more means something else is being printed.
    static let outputLimit = 512 * 1024
    /// Runs start at most this often; requests in between get the last sample.
    static let minInterval: TimeInterval = 10
    /// After a run that gave nothing, the next waits this long: a powermetrics that fails here shouldn't
    /// run as root every 10 s for nothing.
    static let intervalAfterFailure: TimeInterval = 60
    /// Values past this (10 kW) are taken as garbage, not power.
    static let plausibleMilliwatts: ClosedRange<Double> = 0...10_000_000

    /// Runs powermetrics once, as described above, and returns its output. Throws on a non-zero exit.
    static func run() throws -> Data {
        let (status, output) = try TimedProcess.capture(path, arguments, timeout: timeout, limit: outputLimit)
        guard status == 0 else { throw HelperError.unsupported("powermetrics exited \(status)") }
        return output
    }

    /// Reads CPU, GPU and ANE power from powermetrics' plist output. `-f plist` separates samples with a
    /// NUL byte: only the first is read. Recognised, in milliwatts: `processor.cpu_power`, `gpu_power`,
    /// `ane_power`, `combined_power`; failing those, `processor.cpu_energy` etc. (taken as millijoules
    /// over `elapsed_ns`), and `gpu.gpu_power` / `gpu.gpu_energy`. Nil when the output isn't a property
    /// list at all, or holds none of these.
    static func parse(_ data: Data) -> PowerSample? {
        let first = data.split(separator: 0, maxSplits: 1, omittingEmptySubsequences: true).first ?? Data()
        guard !first.isEmpty,
              let root = try? PropertyListSerialization.propertyList(from: Data(first), options: [], format: nil) as? [String: Any]
        else { return nil }
        let processor = root["processor"] as? [String: Any] ?? [:]
        let gpu = root["gpu"] as? [String: Any] ?? [:]
        let seconds = number(root["elapsed_ns"]).map { $0 / 1e9 }.flatMap { $0 > 0 ? $0 : nil }

        func power(_ dict: [String: Any], _ name: String) -> Double? {
            if let mW = number(dict["\(name)_power"]) { return plausible(mW) }
            if let mJ = number(dict["\(name)_energy"]) { return plausible(mJ / (seconds ?? 1)) }
            return nil
        }
        let sample = PowerSample(cpuMilliwatts: power(processor, "cpu"),
                                 gpuMilliwatts: power(processor, "gpu") ?? power(gpu, "gpu"),
                                 aneMilliwatts: power(processor, "ane"),
                                 combinedMilliwatts: number(processor["combined_power"]).flatMap(plausible))
        return sample.isEmpty ? nil : sample
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    private static func plausible(_ mW: Double) -> Double? { plausibleMilliwatts.contains(mW) ? mW : nil }
}

/// The helper's last power sample and its rate limit. Not thread-safe: the service uses it on its queue.
struct PowerSampleCache: Equatable {
    private(set) var sample: PowerSample?
    /// When the run that produced `sample` started.
    private(set) var sampledAt: Date?
    private(set) var lastStart: Date?
    private(set) var running = false
    /// Why the last run gave nothing, if it didn't.
    private(set) var lastFailure: String?

    /// Whether to start a run now: none running and none started within `PowerMetrics.minInterval`.
    /// Starting is recorded here.
    mutating func startIfDue(now: Date) -> Bool {
        guard !running else { return false }
        let interval = lastFailure == nil ? PowerMetrics.minInterval : PowerMetrics.intervalAfterFailure
        if let last = lastStart, now.timeIntervalSince(last) < interval, now >= last { return false }
        lastStart = now
        running = true
        return true
    }

    /// The run's output (or failure). A run that gives nothing readable clears the sample: an old one
    /// must not pass for current.
    mutating func finish(_ result: Result<Data, Error>) {
        running = false
        switch result {
        case .success(let data):
            if let parsed = PowerMetrics.parse(data) {
                sample = parsed
                sampledAt = lastStart
                lastFailure = nil
            } else {
                sample = nil
                lastFailure = "powermetrics' output wasn't understood"
            }
        case .failure(let e):
            sample = nil
            lastFailure = "\(e)"
        }
    }

    /// The sample with its age at `now`.
    func current(now: Date) -> PowerSample? {
        guard var s = sample, let at = sampledAt else { return nil }
        s.ageSeconds = max(0, now.timeIntervalSince(at))
        return s
    }
}
