import Foundation

/// The setup check for Energy Mode: on each source in turn (charger, then battery) it sets Low Power with
/// `pmset -c`/`-b` (never `-a`), or Automatic on a source already in Low Power, reads it back, and then
/// puts every source it touched back as it found it. PASS needs every change read back and the final
/// reading equal to the first. A source whose change fails or doesn't read back ends the check; what
/// was already changed is still put back.
///
/// Version 2 (`SetupFeature.checkVersion`): Low Power Mode is switched as Energy Mode's Low Power, so
/// the check always writes Low Power (version 1 set "a mode other than the current one", which was Low
/// Power only when a source happened to be on Automatic). It also notes whether macOS's own Low Power
/// flag (`lowpowermode`) followed. That is evidence in the result, not a condition for passing.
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
        var tried: [String] = []
        /// What macOS's own Low Power flag read on each source while that source was set to Low Power.
        var flags: [Bool?] = []
        var failure: String?
        for (scope, current) in [(PowerSourceScope.charger, charger), (.battery, battery)] {
            let other: EnergyMode = current == .low ? .automatic : .low
            touched.append((scope, current))
            do {
                let status = try set(other, scope)
                guard status == 0 else { failure = "pmset exited \(status) setting \(other.title) on the \(scope.rawValue)"; break }
            } catch {
                failure = "setting \(other.title) on the \(scope.rawValue) failed: \(error)"
                break
            }
            let after = read()
            let got = after?.mode(for: scope)
            guard got == other else {
                failure = "the \(scope.rawValue) read back \(got?.title ?? "nothing"), not \(other.title)"
                break
            }
            tried.append("\(other.title) on the \(scope.rawValue)")
            if other == .low { flags.append(after?.lowPowerFlag(for: scope)) }
        }
        // Put back every source touched, the last one first, whatever happened above. A put-back counts
        // when it reads back (a pmset stopped at its time limit may still have taken), and one that
        // doesn't is tried once more, as `--verify-adapter`'s restore is: one pmset hiccup mustn't leave a
        // source in Low Power, which Plateau can't undo once the failed check has switched Energy Mode off.
        var notRestored: [String] = []
        for (scope, mode) in touched.reversed() {
            var back = false
            for _ in 0..<2 where !back {
                _ = try? set(mode, scope)
                back = read()?.mode(for: scope) == mode
            }
            if !back { notRestored.append("\(mode.title) on the \(scope.rawValue)") }
        }
        // Put back as found means both modes; the Low Power flag is evidence only (it may lag the mode or
        // start out of step with it).
        let last = read()
        if last?.charger != first.charger || last?.battery != first.battery {
            let why = notRestored.isEmpty ? "" : ": set \(notRestored.joined(separator: " and ")) in System Settings → Battery"
            return (false, (failure.map { $0 + "; " } ?? "") + "Energy Mode wasn't put back as found\(why)")
        }
        if let failure { return (false, failure + "; put back as found") }
        let what = tried == ["Low Power on the charger", "Low Power on the battery"]
            ? "Low Power on the charger and on the battery" : tried.joined(separator: " and ")
        return (true, "set \(what), read each back, and put both back (\(charger.title) / \(battery.title)); "
                + Self.flagWords(flags))
    }

    /// What the Low Power flag did while a source was set to Low Power, in the result's words.
    static func flagWords(_ flags: [Bool?]) -> String {
        let flag = "macOS's own Low Power flag"
        if flags.isEmpty { return "\(flag) wasn't looked at (no source was set to Low Power)" }
        if flags.allSatisfy({ $0 == true }) { return "\(flag) followed" }
        if flags.allSatisfy({ $0 == nil }) { return "\(flag) wasn't reported" }
        return "\(flag) didn't follow"
    }
}

/// The setup check for power samples: one `powermetrics` sample counts when it reports both the CPU's
/// and the GPU's power.
enum PowerSampleCheck {
    static func passed(_ s: PowerSample) -> Bool { s.cpuMilliwatts != nil && s.gpuMilliwatts != nil }
}
