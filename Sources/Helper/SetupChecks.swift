import Foundation

/// The setup checks that need nothing but a program to run: Energy Mode and the power sample. Here,
/// not in the daemon's wiring, so the pass rules are tested with stand-ins for `pmset` and
/// `powermetrics`. (The charger and macOS-limit checks are `AdapterVerification` and
/// `MacOSLimitVerification`, which the daemon gives a live SMC.)
enum SetupChecks {
    /// `PowerModeVerification`, with the evidence a pass records in the policy file.
    static func energyMode(read: @escaping () -> EnergyModeReading?,
                           set: @escaping (EnergyMode, PowerSourceScope) throws -> Int32,
                           now: @escaping () -> Date = Date.init) -> SetupCheck {
        { stop, log in
            if let why = stop.reason { return .stopped(why) }
            let (passed, detail) = PowerModeVerification(read: read, set: set).run()
            log(detail)
            return passed ? .passed(evidence: "Energy Mode \(detail), \(ISO8601DateFormatter().string(from: now()))") : .failed(detail)
        }
    }

    /// One read-only power sample: it passes when it holds both a CPU and a GPU power figure.
    static func powerSample(sample: @escaping () throws -> PowerSample?, now: @escaping () -> Date = Date.init) -> SetupCheck {
        { stop, log in
            if let why = stop.reason { return .stopped(why) }
            do {
                let s = try sample()
                log("powermetrics: CPU \(s?.cpuMilliwatts.map { "\(Int($0)) mW" } ?? "none"), GPU \(s?.gpuMilliwatts.map { "\(Int($0)) mW" } ?? "none")")
                guard let s, PowerSampleCheck.passed(s) else { return .failed("powermetrics gave no CPU and GPU power reading") }
                return .passed(evidence: "powermetrics sample with CPU and GPU power, \(ISO8601DateFormatter().string(from: now()))")
            } catch {
                return .failed("powermetrics failed: \(error)")
            }
        }
    }
}
