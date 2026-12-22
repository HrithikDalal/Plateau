import Foundation

/// The setup check for Energy Mode: on each source in turn (charger, then battery) it sets a mode other
/// than the current one with `pmset -c`/`-b` (never `-a`), reads it back, and then puts every source it
/// touched back as it found it. PASS needs every change read back and the final reading equal to the
/// first. A source whose change fails or doesn't read back ends the check; what was already changed is
/// still put back.
struct PowerModeVerification {
    /// Energy Mode on both sources, parsed. nil: unreadable.
    var read: () -> EnergyModeReading?

    /// This Mac's reading, as the daemon's check reads it: `pmset -g custom`, the report with a section
    /// per power source (plain `pmset -g` shows only the source in use).
    static func readLive(timeout: TimeInterval) -> EnergyModeReading? { EnergyModeReader.read(timeout: timeout) }
    /// One `pmset` run for one source; returns its exit status.
    var set: (EnergyMode, PowerSourceScope) throws -> Int32

    func run() -> (passed: Bool, detail: String) {
        guard let first = read(), let charger = first.charger, let battery = first.battery else {
            return (false, "Energy Mode couldn't be read for both sources")
        }
        var touched: [(PowerSourceScope, EnergyMode)] = []
        var failure: String?
        for (scope, current) in [(PowerSourceScope.charger, charger), (.battery, battery)] {
            guard let other = EnergyMode.allCases.first(where: { $0 != current }) else { continue }
            touched.append((scope, current))
            do {
                let status = try set(other, scope)
                guard status == 0 else { failure = "pmset exited \(status) setting \(other.title) on the \(scope.rawValue)"; break }
            } catch {
                failure = "setting \(other.title) on the \(scope.rawValue) failed: \(error)"
                break
            }
            let got = read()?.mode(for: scope)
            guard got == other else {
                failure = "the \(scope.rawValue) read back \(got?.title ?? "nothing"), not \(other.title)"
                break
            }
        }
        // Put back every source touched, the last one first, whatever happened above.
        var notRestored: [String] = []
        for (scope, mode) in touched.reversed() {
            let status = try? set(mode, scope)
            if status != 0 { notRestored.append(scope.rawValue) }
        }
        let last = read()
        if last != first {
            let why = notRestored.isEmpty ? "" : " (pmset failed on the \(notRestored.joined(separator: " and ")))"
            return (false, (failure.map { $0 + "; " } ?? "") + "Energy Mode wasn't put back as found\(why)")
        }
        if let failure { return (false, failure + "; put back as found") }
        return (true, "set a different mode on the charger and on the battery, read each back, and put both back (\(charger.title) / \(battery.title))")
    }
}

/// The setup check for power samples: one `powermetrics` sample counts when it reports both the CPU's
/// and the GPU's power.
enum PowerSampleCheck {
    static func passed(_ s: PowerSample) -> Bool { s.cpuMilliwatts != nil && s.gpuMilliwatts != nil }
}
