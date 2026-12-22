import Foundation

/// A stop request raised from signal sources or the system-sleep hook and polled by the test loop.
/// Setting it is the only thing those contexts do; all hardware work stays on the test's own thread.
final class StopRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var why: String?
    var reason: String? { lock.lock(); defer { lock.unlock() }; return why }
    func request(_ reason: String) { lock.lock(); if why == nil { why = reason }; lock.unlock() }
}

/// The supervised charger-off test, free of IOKit power and signal plumbing so it can run against a fake SMC.
///
/// Order of events:
///  1. Preconditions, nothing written: charger-control key present, it reads the "on" value, no
///     outstanding Plateau change on disk, charger connected, battery at least `minimumPercent`.
///  2. Baseline readings.
///  3. Record the change on disk, write "off", read the key back.
///  4. Off-phase readings until the battery gauge has refreshed (or `phaseMaxSeconds`), polling for a stop.
///  5. Restore through the controller's rollback, read back; one direct retry if it didn't take.
///  6. Readings after restoring until the gauge has refreshed again (skipped when stopped early), then a verdict.
///
/// Why the phases wait for the gauge: on this Mac the battery gauge refreshes its current reading about
/// once a minute, counted from its previous refresh. Refreshes can also come off that cycle around a
/// plug-state change, and one taken at the switch samples the current before it has settled (a real
/// unplug read 0 mA for the next 60 s; a replug read the old drain for 6 s; recorded 2026-12-17). The
/// first live run used fixed 15 s and 8 s windows, so every current it saw was stale. Now a current reading only counts once
/// the gauge has refreshed at least `freshAfterSeconds` after the switch. The SMC's charger-input power
/// (PDTR), which fell to 0 W within about a second of a real unplug, is a second, live signal.
struct AdapterVerification {
    struct Environment {
        var smc: SMCAccess
        var controller: SMCController
        var read: () -> BatterySnapshot?
        var wait: (TimeInterval) -> Void
        var stop: StopRequest
        var log: (String) -> Void
        /// Runs once the restore has been attempted, whatever its outcome (lets the sleep hook proceed).
        var onRestoreAttempted: () -> Void = {}
        /// Wall-clock time in seconds since 1970, compared with the gauge's own refresh time.
        var now: () -> TimeInterval = { Date().timeIntervalSince1970 }
        /// Charger input power in watts, read live from the SMC; nil when this Mac has no such reading.
        var inputPower: () -> Double? = { nil }
    }

    enum Outcome: Equatable {
        /// A precondition failed or a stop arrived before anything was written.
        case refused(String)
        case pass
        case inconclusive(String)
        /// Stopped early (signal or sleep). The key was restored and read back as "on".
        case interrupted(String)
        /// The key did not read back as "on" after the restore and a retry.
        case restoreFailed([UInt8]?)
    }

    struct Sample {
        var phase: String
        var snapshot: BatterySnapshot
        /// Charger input power at the moment of the reading, if available.
        var inputW: Double?
        /// Wall-clock time of the reading.
        var at: TimeInterval
    }

    struct Report {
        var outcome: Outcome
        var offReadBack: [UInt8]?
        var restoredReadBack: [UInt8]?
        var samples: [Sample] = []
        var offStartedAt: TimeInterval?
        var restoredAt: TimeInterval?

        var exitCode: Int32 {
            switch outcome {
            case .pass: return 0
            case .refused: return 1
            case .inconclusive: return 2
            case .restoreFailed: return 3
            case .interrupted: return 130
            }
        }
    }

    static let baselineSeconds = 5
    /// A gauge refresh counts as fresh only this long after the switch: one taken at or just after the
    /// switch samples the current before it has settled.
    static let freshAfterSeconds: TimeInterval = 10
    /// Hard cap on the off phase and on the phase after restoring.
    static let phaseMaxSeconds = 150
    static let ticksPerSecond = 4
    static let minimumPercent = 30
    /// Seconds after a switch before the charger-input reading must have settled.
    static let settleSeconds: TimeInterval = 3
    /// Charger input at or below this counts as off; above it, as on.
    static let inputOffWatts = 1.0
    static let drainMA = -100

    /// Fresh gauge refreshes needed in each phase: one when the live charger-input reading backs it up, two without.
    static func freshRefreshesNeeded(inputAvailable: Bool) -> Int { inputAvailable ? 1 : 2 }

    static let disconnectedNote = "the charger was disconnected during the test"

    let env: Environment

    func run() -> Report {
        let ctl = env.controller
        guard let method = ctl.probe.adapterControl else { return Report(outcome: .refused("No charger-control key on this Mac.")) }
        let key = method == .chie ? SMCKeys.chie : SMCKeys.ch0i
        let onBytes = SMCKeys.adapterBytes(enabled: true, method: method)
        let offBytes = SMCKeys.adapterBytes(enabled: false, method: method)

        // 1. Preconditions. Nothing has been written if any of these fail.
        if !ctl.outstandingChanges(ignoringMacOSLimit: true).isEmpty {
            return Report(outcome: .refused("A previous Plateau change is still recorded. Run --reset first, then check \(key) reads \(hex(onBytes))."))
        }
        guard let before = try? env.smc.read(key).bytes else { return Report(outcome: .refused("\(key) couldn't be read.")) }
        guard before == onBytes else {
            return Report(outcome: .refused("\(key) reads \(hex(before)), not \(hex(onBytes)). Something else (another battery app?) may be controlling the charger. Quit it and check again."))
        }
        guard let start = env.read() else { return Report(outcome: .refused("Battery unreadable.")) }
        guard start.isPluggedIn else { return Report(outcome: .refused("Plug in the charger first.")) }
        guard start.percent >= Self.minimumPercent else {
            return Report(outcome: .refused("Battery at \(start.percent)%: needs at least \(Self.minimumPercent)%."))
        }
        guard start.gaugeUpdatedAt != nil else {
            return Report(outcome: .refused("The battery gauge doesn't report when it last refreshed, so the test couldn't tell fresh readings from old ones."))
        }

        var report = Report(outcome: .inconclusive("not finished"))
        let inputAvailable = env.inputPower() != nil
        let need = Self.freshRefreshesNeeded(inputAvailable: inputAvailable)
        env.log("\(key) reads \(hex(before)) (charger on). Turning the charger off until the battery gauge has refreshed \(need == 1 ? "once" : "twice"), then back on.")
        env.log("The gauge refreshes about once a minute, so each phase usually takes about \(need == 1 ? "60" : "120") s and never more than \(Self.phaseMaxSeconds) s. Ctrl-C restores within a second.")
        env.log(inputAvailable ? "Charger input power is readable and is checked too." : "No charger-input reading on this Mac, so two gauge refreshes are needed per phase.")

        // 2. Baseline.
        if let why = sample("baseline", into: &report, stoppable: true, maxSeconds: Self.baselineSeconds, done: { _, _ in false }) {
            return Report(outcome: .refused("Stopped before anything was written (\(why))."), samples: report.samples)
        }

        // 3. Record, write, read back.
        do {
            try ctl.recordForVerification(.adapter)
        } catch {
            return Report(outcome: .refused("Couldn't record the change for rollback, so nothing was written: \(error)"), samples: report.samples)
        }
        var problems: [String] = []
        let offAt = env.now()
        report.offStartedAt = offAt
        do {
            try env.smc.write(key, bytes: offBytes)
        } catch {
            problems.append("writing \(hex(offBytes)) failed: \(error)")
        }
        report.offReadBack = try? env.smc.read(key).bytes
        env.log("  wrote \(hex(offBytes)), reads back \(report.offReadBack.map(hex) ?? "unreadable")")
        if report.offReadBack != offBytes { problems.append("\(key) read back \(report.offReadBack.map(hex) ?? "nothing") after writing \(hex(offBytes))") }

        // 4. Off phase (skipped if the write didn't take), until the gauge has refreshed.
        var stopped: String?
        if problems.isEmpty {
            stopped = sample("charger-off", into: &report, stoppable: true, maxSeconds: Self.phaseMaxSeconds,
                             done: { samples, elapsed in Self.freshRefreshes(samples, since: offAt) >= need && elapsed >= Self.settleSeconds })
        }

        // 5. Restore and confirm.
        stopped = stopped ?? env.stop.reason
        ctl.rollBack(why: stopped.map { "verification stopped: \($0)" } ?? "verification finished")
        report.restoredAt = env.now()
        report.restoredReadBack = try? env.smc.read(key).bytes
        if report.restoredReadBack != onBytes {
            env.log("  restore didn't take (reads \(report.restoredReadBack.map(hex) ?? "nothing")); retrying once")
            try? env.smc.write(key, bytes: onBytes)
            report.restoredReadBack = try? env.smc.read(key).bytes
        }
        env.onRestoreAttempted()
        guard report.restoredReadBack == onBytes else {
            env.log("""

            RESTORE FAILED: \(key) reads \(report.restoredReadBack.map(hex) ?? "nothing"), expected \(hex(onBytes)).
            The change is still recorded on disk. Run the same binary with --reset now, then re-check \(key).
            """)
            report.outcome = .restoreFailed(report.restoredReadBack)
            return report
        }
        env.log("  restored: \(key) reads \(hex(onBytes)) again")
        if !ctl.confirmRestored(.adapter) {   // read back at the default, so the record can go
            env.log("  NOTE: the charger is back on, but the rollback record couldn't be cleared: run --reset to clear it.")
        }
        if let stopped {
            report.outcome = .interrupted(stopped)
            return report
        }
        if !problems.isEmpty {
            report.outcome = .inconclusive(problems.joined(separator: "; "))
            return report
        }

        // 6. After restoring, until the gauge has refreshed again, then the verdict. The charger is
        // already back on, so a stop here only cuts the readings short.
        let restoredAt = report.restoredAt!
        if let why = sample("restored", into: &report, stoppable: true, maxSeconds: Self.phaseMaxSeconds,
                            done: { samples, elapsed in Self.freshRefreshes(samples, since: restoredAt) >= need && elapsed >= Self.settleSeconds }) {
            report.outcome = .interrupted(why)
            return report
        }
        report.outcome = Self.verdict(report.samples, offAt: offAt, restoredAt: restoredAt, inputAvailable: inputAvailable)
        return report
    }

    /// Takes one reading a second until `done` (given this phase's samples and the seconds since it began)
    /// or `maxSeconds`, polling for a stop request four times a second. Returns the stop reason.
    private func sample(_ phase: String, into report: inout Report, stoppable: Bool, maxSeconds: Int,
                        done: ([Sample], TimeInterval) -> Bool) -> String? {
        let began = env.now()
        var mine: [Sample] = []
        for _ in 0..<maxSeconds {
            if stoppable, let why = env.stop.reason { return why }
            if let s = env.read() {
                let item = Sample(phase: phase, snapshot: s, inputW: env.inputPower(), at: env.now())
                mine.append(item)
                report.samples.append(item)
                let age = s.gaugeUpdatedAt.map { "\(max(0, Int(item.at) - $0)) s old" } ?? "age unknown"
                let fresh = phase != "baseline" && Self.isFresh(s, since: began) ? "  fresh" : ""
                env.log(String(format: "  %-11@ plugged=%@ current=%6d mA (gauge %@)  input=%@  %d%%%@",
                               phase as NSString, s.isPluggedIn ? "yes" : "no ", s.amperageMA, age as NSString,
                               (item.inputW.map { String(format: "%5.1f W", $0) } ?? "  n/a") as NSString,
                               s.percent, fresh as NSString))
            }
            if done(mine, env.now() - began) { return nil }
            for _ in 0..<Self.ticksPerSecond {
                if stoppable, let why = env.stop.reason { return why }
                env.wait(1.0 / Double(Self.ticksPerSecond))
            }
        }
        return stoppable ? env.stop.reason : nil
    }

    /// True if the gauge refreshed this reading at least `freshAfterSeconds` after `since`.
    static func isFresh(_ s: BatterySnapshot, since: TimeInterval) -> Bool {
        guard let t = s.gaugeUpdatedAt else { return false }
        return TimeInterval(t) >= since + freshAfterSeconds
    }

    /// Readings of one gauge refresh needed before it counts.
    static let confirmReadings = 2

    /// The fresh gauge refreshes in `samples`, one reading each (the latest of that refresh). A refresh
    /// counts once it has been read `confirmReadings` times, or once a newer refresh has been read after it
    /// (a gauge that refreshes every second). A reading taken while the gauge was mid-refresh can pair the
    /// new refresh time with the old current (second live run, 2026-12-17), so the newest refresh's first
    /// reading never decides anything on its own: a later reading of the same refresh supersedes it.
    static func settledFresh(_ samples: [Sample], since: TimeInterval) -> [Sample] {
        var groups: [Int: [Sample]] = [:]
        var order: [Int] = []
        for s in samples where isFresh(s.snapshot, since: since) {
            guard let t = s.snapshot.gaugeUpdatedAt else { continue }
            if groups[t] == nil { order.append(t) }
            groups[t, default: []].append(s)
        }
        return order.enumerated().compactMap { i, t in
            guard let g = groups[t], g.count >= confirmReadings || i < order.count - 1 else { return nil }
            return g.last
        }
    }

    /// Fresh gauge refreshes in `samples` that count (see `settledFresh`).
    static func freshRefreshes(_ samples: [Sample], since: TimeInterval) -> Int {
        settledFresh(samples, since: since).count
    }

    /// PASS needs, from fresh gauge refreshes only: the battery drained with the charger off and stopped
    /// draining after the restore. When the charger-input reading exists it must agree: input above 1 W
    /// before, at or below 1 W while off, above 1 W after. The charger must have been physically connected
    /// before and after. macOS's "plugged in" flag during the off phase is reported but not required.
    /// A failed check means only that the test couldn't confirm the switch, never that it doesn't work.
    static func verdict(_ samples: [Sample], offAt: TimeInterval, restoredAt: TimeInterval, inputAvailable: Bool) -> Outcome {
        let base = samples.filter { $0.phase == "baseline" }
        let off = samples.filter { $0.phase == "charger-off" }
        let after = samples.filter { $0.phase == "restored" }
        guard !base.isEmpty, !off.isEmpty, !after.isEmpty else { return .inconclusive("not enough readings") }
        let afterSettled = after.filter { $0.at >= restoredAt + settleSeconds }
        guard base.allSatisfy(\.snapshot.isPluggedIn), afterSettled.allSatisfy(\.snapshot.isPluggedIn) else {
            return .inconclusive(Self.disconnectedNote)
        }
        let need = freshRefreshesNeeded(inputAvailable: inputAvailable)
        let offFresh = settledFresh(off, since: offAt)
        let afterFresh = settledFresh(after, since: restoredAt)
        guard freshRefreshes(off, since: offAt) >= need else {
            return .inconclusive("the battery gauge didn't refresh while the charger was off, so no current reading could be trusted")
        }
        guard freshRefreshes(after, since: restoredAt) >= need else {
            return .inconclusive("the battery gauge didn't refresh after the restore, so no current reading could be trusted")
        }
        let freshOffCurrent = offFresh.map(\.snapshot.amperageMA).min() ?? 0
        if inputAvailable {
            // An unreadable input reading must not pass for "0 W, charger off".
            guard (base + off + after).allSatisfy({ $0.inputW != nil }) else {
                return .inconclusive("charger input couldn't be read for part of the test")
            }
            guard base.allSatisfy({ ($0.inputW ?? 0) > inputOffWatts }) else {
                return .inconclusive("charger input already read 1 W or less before the switch, so it can't show the change")
            }
            let offSettled = off.filter { $0.at >= offAt + settleSeconds }
            if let high = offSettled.first(where: { ($0.inputW ?? 0) > inputOffWatts }) {
                return .inconclusive(String(format: "charger input still read %.1f W with the charger switched off; fresh battery current %d mA",
                                            high.inputW ?? 0, freshOffCurrent))
            }
            guard afterSettled.allSatisfy({ ($0.inputW ?? 0) > inputOffWatts }) else {
                return .inconclusive("charger input didn't come back after the restore")
            }
        }
        guard offFresh.allSatisfy({ $0.snapshot.amperageMA < drainMA }) else {
            let current = offFresh.map(\.snapshot.amperageMA).max() ?? 0
            return .inconclusive(inputAvailable
                ? "charger input fell to 1 W or less, but fresh battery readings showed no drain (\(current) mA)"
                : "fresh battery readings with the charger off showed no drain (\(current) mA)")
        }
        guard afterFresh.allSatisfy({ $0.snapshot.amperageMA > drainMA }) else {
            return .inconclusive("fresh battery readings after the restore still showed a drain")
        }
        return .pass
    }
}

func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }

extension FileTrust {
    /// A binary run with sudo must not be replaceable by a non-root user: the file and every
    /// directory above it must be root-owned and not group/other-writable (a sticky directory,
    /// such as /var/tmp, is allowed because others can't rename or replace root's entries in it).
    static func isTrustedExecutable(_ path: String,
                                    stat statFn: (String) -> (uid: uid_t, mode: mode_t)? = FileTrust.statInfo) -> (Bool, String) {
        guard let f = statFn(path) else { return (false, "can't stat \(path)") }
        guard f.uid == 0, f.mode & 0o022 == 0 else { return (false, "\(path) isn't root-owned and protected") }
        var dir = (path as NSString).deletingLastPathComponent
        while !dir.isEmpty {
            guard let d = statFn(dir) else { return (false, "can't stat \(dir)") }
            let sticky = d.mode & 0o1000 != 0
            guard d.uid == 0, d.mode & 0o022 == 0 || sticky else { return (false, "\(dir) can be changed by a non-root user") }
            if dir == "/" { break }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return (true, "")
    }

    static func statInfo(_ path: String) -> (uid: uid_t, mode: mode_t)? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return (st.st_uid, st.st_mode)
    }
}
