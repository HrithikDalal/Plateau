import Foundation
import Testing

/// Power by component (protocol 3): the helper runs `/usr/bin/powermetrics` with fixed arguments, at most
/// every 10 s, only with the policy's `powerMetrics` on. Its real output has NOT been seen on this Mac
/// (root only): these samples are plausible shapes, written from what powermetrics prints elsewhere.
@Suite("Power sample: powermetrics' output, read tolerantly")
struct PowerMetricsParseTests {
    static func plist(_ body: String) -> Data {
        Data(("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>\(body)</dict></plist>
        """ + "\u{0}").utf8)
    }

    /// The shape recent macOS releases are reported to print: power in mW under `processor`.
    static let modern = plist("""
        <key>is_delta</key><true/><key>elapsed_ns</key><integer>1003412958</integer>
        <key>hw_model</key><string>Mac16,7</string>
        <key>processor</key><dict>
          <key>clusters</key><array><dict><key>name</key><string>E-Cluster</string><key>freq_hz</key><real>1020000000</real></dict></array>
          <key>cpu_power</key><real>1234.56</real><key>gpu_power</key><integer>87</integer>
          <key>ane_power</key><integer>0</integer><key>combined_power</key><real>1321.56</real>
        </dict>
        <key>gpu</key><dict><key>freq_hz</key><real>338000000</real><key>idle_ratio</key><real>0.97</real></dict>
        """)

    @Test func theModernShapeIsRead() throws {
        let s = try #require(PowerMetrics.parse(Self.modern))
        #expect(s.cpuMilliwatts == 1234.56 && s.gpuMilliwatts == 87 && s.aneMilliwatts == 0 && s.combinedMilliwatts == 1321.56)
    }

    /// Older releases print energy (`*_energy`, mJ over the sample) instead: divided by the sample time.
    @Test func energyOverTheSampleIsReadAsPower() throws {
        let one = try #require(PowerMetrics.parse(Self.plist("""
            <key>elapsed_ns</key><integer>1000000000</integer>
            <key>processor</key><dict><key>cpu_energy</key><integer>900</integer><key>gpu_energy</key><integer>40</integer>
            <key>ane_energy</key><integer>12</integer></dict>
            """)))
        #expect(one.cpuMilliwatts == 900 && one.gpuMilliwatts == 40 && one.aneMilliwatts == 12 && one.combinedMilliwatts == nil)
        let half = try #require(PowerMetrics.parse(Self.plist("""
            <key>elapsed_ns</key><integer>500000000</integer>
            <key>processor</key><dict><key>cpu_energy</key><integer>900</integer></dict>
            """)))
        #expect(half.cpuMilliwatts == 1800)
        // No sample time: taken as the one second asked for.
        let noTime = try #require(PowerMetrics.parse(Self.plist("<key>processor</key><dict><key>cpu_energy</key><integer>700</integer></dict>")))
        #expect(noTime.cpuMilliwatts == 700)
    }

    @Test func theGPUSectionIsAFallback() throws {
        let s = try #require(PowerMetrics.parse(Self.plist("""
            <key>processor</key><dict><key>cpu_power</key><integer>500</integer></dict>
            <key>gpu</key><dict><key>gpu_power</key><real>33.5</real></dict>
            """)))
        #expect(s.gpuMilliwatts == 33.5 && s.aneMilliwatts == nil)
    }

    @Test func missingOrOddValuesAreNilNotGuessed() throws {
        let partial = try #require(PowerMetrics.parse(Self.plist("""
            <key>processor</key><dict><key>cpu_power</key><string>12</string><key>gpu_power</key><true/>
            <key>ane_power</key><integer>-3</integer><key>combined_power</key><real>99</real></dict>
            """)))
        #expect(partial.cpuMilliwatts == nil && partial.gpuMilliwatts == nil && partial.aneMilliwatts == nil)
        #expect(partial.combinedMilliwatts == 99)
        #expect(PowerMetrics.parse(Self.plist("<key>processor</key><dict><key>cpu_power</key><real>1e12</real></dict>")) == nil, "10 kW and up is garbage")
        #expect(PowerMetrics.parse(Self.plist("<key>tasks</key><array/>")) == nil, "nothing recognised")
        #expect(PowerMetrics.parse(Data("Machine model: Mac16,7\n*** Sampled system activity ***\n".utf8)) == nil, "text, not a plist")
        #expect(PowerMetrics.parse(Data()) == nil)
        #expect(PowerMetrics.parse(Data([0, 0])) == nil)
    }

    @Test func onlyTheFirstSampleIsRead() throws {
        var two = Self.plist("<key>processor</key><dict><key>cpu_power</key><integer>100</integer></dict>")
        two.append(Self.plist("<key>processor</key><dict><key>cpu_power</key><integer>200</integer></dict>"))
        #expect(try #require(PowerMetrics.parse(two)).cpuMilliwatts == 100)
        // A leading NUL (a previous sample's terminator) is skipped.
        var lead = Data([0])
        lead.append(Self.plist("<key>processor</key><dict><key>cpu_power</key><integer>300</integer></dict>"))
        #expect(try #require(PowerMetrics.parse(lead)).cpuMilliwatts == 300)
    }

    /// The only program and arguments the helper can run for this: fixed, absolute, one sample.
    @Test func theCommandIsFixed() {
        #expect(PowerMetrics.path == "/usr/bin/powermetrics")
        #expect(PowerMetrics.arguments == ["-n", "1", "-i", "1000", "-s", "cpu_power,gpu_power", "-f", "plist"])
        #expect(PowerMetrics.minInterval == 10 && PowerMetrics.timeout <= 5 && PowerMetrics.outputLimit <= 1_048_576)
    }
}

@Suite("Power sample: the helper's cache and rate limit")
struct PowerSampleCacheTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func atMostOneRunEveryTenSecondsAndOneAtATime() {
        var c = PowerSampleCache()
        var started = c.startIfDue(now: t0)
        #expect(started)
        started = c.startIfDue(now: t0 + 20)
        #expect(!started, "one at a time")
        c.finish(.success(PowerMetricsParseTests.modern))
        started = c.startIfDue(now: t0 + 9.9)
        #expect(!started, "not within 10 s of the last start")
        #expect(c.current(now: t0 + 4)?.ageSeconds == 4)
        #expect(c.current(now: t0 + 4)?.cpuMilliwatts == 1234.56)
        started = c.startIfDue(now: t0 + 10)
        #expect(started)
    }

    @Test func aFailedOrUnreadableRunClearsTheSample() {
        var c = PowerSampleCache()
        _ = c.startIfDue(now: t0)
        c.finish(.success(PowerMetricsParseTests.modern))
        _ = c.startIfDue(now: t0 + 10)
        c.finish(.success(Data("garbage".utf8)))
        #expect(c.current(now: t0 + 11) == nil && c.lastFailure == "powermetrics' output wasn't understood")
        _ = c.startIfDue(now: t0 + 20)
        c.finish(.failure(TimedProcess.Failure.timedOut("/usr/bin/powermetrics", 5)))
        #expect(c.current(now: t0 + 21) == nil && c.lastFailure?.contains("didn't finish") == true)
    }
}

@Suite("Timed process: output kept, capped and time-limited")
struct TimedCaptureTests {
    @Test func outputAndStatusAreReturned() throws {
        let (status, out) = try TimedProcess.capture("/bin/echo", ["hello"], timeout: 2, limit: 100)
        #expect(status == 0 && String(decoding: out, as: UTF8.self) == "hello\n")
        #expect(try TimedProcess.capture("/usr/bin/false", [], timeout: 2, limit: 100).status == 1)
    }

    @Test func tooMuchOutputStopsTheProgram() {
        let started = Date()
        #expect(throws: TimedProcess.Failure.outputTooLarge("/usr/bin/yes", 10_000)) {
            try TimedProcess.capture("/usr/bin/yes", [], timeout: 5, limit: 10_000)
        }
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test func aStuckProgramIsStoppedAtTheLimit() {
        let started = Date()
        #expect(throws: TimedProcess.Failure.timedOut("/bin/sleep", 0.3)) {
            try TimedProcess.capture("/bin/sleep", [Self.uniqueSeconds.capture], timeout: 0.3, limit: 100)
        }
        #expect(Date().timeIntervalSince(started) < 2.5, "stopped, not waited for")
        #expect(Self.goneSoon(Self.pattern(Self.uniqueSeconds.capture)), "the program was stopped, not left running")
    }

    /// Engineer r1 minor 5: `run` must stop the program too, not just stop waiting for it.
    @Test func runStopsAStuckProgram() {
        #expect(throws: TimedProcess.Failure.timedOut("/bin/sleep", 0.3)) {
            try TimedProcess.run("/bin/sleep", [Self.uniqueSeconds.run], timeout: 0.3)
        }
        #expect(Self.goneSoon(Self.pattern(Self.uniqueSeconds.run)))
    }

    /// Gone within 2 s: a runner that never stops the program leaves it running for 30 s.
    static func goneSoon(_ commandLine: String) -> Bool {
        for _ in 0..<20 { if !running(commandLine) { return true }; Thread.sleep(forTimeInterval: 0.1) }
        return false
    }

    /// Sleep lengths no other test run uses: pgrep looks system-wide, and another copy of this suite
    /// running at the same time (a reviewer's, say) would otherwise be mistaken for a leftover.
    static let uniqueSeconds: (capture: String, run: String) = {
        let tag = String(format: "%06d", Int(getpid()) % 1_000_000)
        return ("31.\(tag)1", "27.\(tag)2")
    }()
    static func pattern(_ seconds: String) -> String { "^/bin/sleep " + seconds.replacingOccurrences(of: ".", with: "[.]") + "$" }

    /// Whether a process whose whole command line matches this pattern is running (pgrep: read-only).
    /// Anchored, so a shell or tool that merely mentions the command doesn't count.
    static func running(_ commandLine: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", commandLine]
        p.standardOutput = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

@Suite("Power sample: the helper's command")
struct PowerSampleServiceTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-power-\(UUID().uuidString)").path
    final class Runs { var n = 0; var output: Result<Data, Error> = .success(PowerMetricsParseTests.modern) }

    func make(policy: WritePolicy, runs: Runs) -> HelperService {
        let smc = FakeSMC.thisMac()
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: policy, policyNote: "test",
                                store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false), batteryPercent: { 80 })
        return HelperService(controller: ctl, now: t0, setLowPowerMode: { _, _ in 1 },
                             runPowerMetrics: { done in runs.n += 1; done(runs.output) })
    }

    @Test func refusedAndNothingRunsWithThePolicyOff() {
        let runs = Runs()
        let s = make(policy: WritePolicy(adapterControl: true), runs: runs)
        let r = s.process(HelperRequest(command: .powerSample), now: t0)
        #expect(!r.ok && r.error == HelperService.powerMetricsDisabled && r.powerSample == nil)
        #expect(runs.n == 0)
    }

    @Test func runsAtMostEveryTenSecondsAndOtherwiseReturnsTheLastSample() {
        let runs = Runs()
        let s = make(policy: WritePolicy(powerMetrics: true), runs: runs)
        let first = s.process(HelperRequest(command: .powerSample), now: t0)
        #expect(first.ok && first.powerSample?.cpuMilliwatts == 1234.56 && first.powerSample?.ageSeconds == 0)
        let cached = s.process(HelperRequest(command: .powerSample), now: t0 + 6)
        #expect(cached.powerSample?.ageSeconds == 6 && runs.n == 1)
        _ = s.process(HelperRequest(command: .powerSample), now: t0 + 10)
        #expect(runs.n == 2)
        // A failed run: no sample (an old one doesn't pass for new), the reply says why, and the next run
        // waits 60 s, not 10 (engineer r1 minor 3).
        runs.output = .failure(TimedProcess.Failure.timedOut(PowerMetrics.path, PowerMetrics.timeout))
        #expect(s.process(HelperRequest(command: .powerSample), now: t0 + 20).powerSample == nil)
        let failed = s.process(HelperRequest(command: .powerSample), now: t0 + 25)
        #expect(!failed.ok && failed.error?.hasPrefix("No power sample: powermetrics didn't finish") == true && runs.n == 3)
        _ = s.process(HelperRequest(command: .powerSample), now: t0 + 50)
        #expect(runs.n == 3, "backed off after the failure")
        runs.output = .success(PowerMetricsParseTests.modern)
        let back = s.process(HelperRequest(command: .powerSample), now: t0 + 80)
        #expect(runs.n == 4 && back.ok && back.powerSample != nil)
    }

    /// A launcher that hands back later (as the daemon's does): the reply never waits for the run.
    @Test func theReplyDoesntWaitForTheRun() {
        let smc = FakeSMC.thisMac()
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: WritePolicy(powerMetrics: true), policyNote: "",
                                store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false), batteryPercent: { 80 })
        var pending: ((Result<Data, Error>) -> Void)?
        let s = HelperService(controller: ctl, now: t0, setLowPowerMode: { _, _ in 1 }, runPowerMetrics: { pending = $0 })
        #expect(s.process(HelperRequest(command: .powerSample), now: t0).powerSample == nil, "none yet")
        #expect(s.process(HelperRequest(command: .powerSample), now: t0 + 1).powerSample == nil && s.power.running)
        pending?(.success(PowerMetricsParseTests.modern))
        #expect(s.process(HelperRequest(command: .powerSample), now: t0 + 3).powerSample?.ageSeconds == 3)
    }

    /// Asking for a sample doesn't keep a discharge alive: only the app's apply does.
    @Test func aSampleRequestIsntContact() {
        let runs = Runs()
        let s = make(policy: WritePolicy(adapterControl: true, powerMetrics: true), runs: runs)
        _ = s.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)), now: t0)
        _ = s.process(HelperRequest(command: .powerSample), now: t0 + 60)
        #expect(s.watchdogTick(now: t0 + 95) == [.heartbeatLost])
    }
}

@Suite("Power sample: the policy switch")
struct PowerMetricsPolicyTests {
    @Test func offWhenAbsentAndOnlyWithAStampForThisMac() throws {
        let old = try JSONDecoder().decode(WritePolicy.self, from: Data(#"{"adapterControl":true}"#.utf8))
        #expect(!old.powerMetrics)
        let id = MachineIdentity(model: "Mac16,7", osBuild: "26C62")
        let (unstamped, note) = WritePolicy.load(data: Data(#"{"powerMetrics":true}"#.utf8), ownerUID: 0, mode: 0o644, identity: id)
        #expect(!unstamped.powerMetrics && note.contains("powerMetrics"))
        let (stamped, _) = WritePolicy.load(data: Data(#"{"powerMetrics":true,"verifiedOn":{"powerMetrics":"\#(id.stamp)"}}"#.utf8),
                                            ownerUID: 0, mode: 0o644, identity: id)
        #expect(stamped.powerMetrics && stamped.anyEnabled)
    }
}

@Suite("Power sample: the app asks only when allowed")
@MainActor
struct PowerSampleModelTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        return model
    }

    @Test func nothingIsAskedWithThePolicyOff() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        let model = start(mac)
        model.powerBreakdown.wanted = true
        mac.run(60, model: model)
        #expect(!model.canSamplePower && !model.requestPowerSample())
        #expect(!mac.sent.contains(.powerSample) && mac.powerMetricsRuns == 0)
        #expect(model.currentPowerSample == nil)
    }

    @Test func whileWantedItIsAskedEveryTenSecondsAndShown() {
        let mac = FakeMac(policy: WritePolicy(powerMetrics: true))
        mac.powerMetricsOutput = .success(PowerMetricsParseTests.modern)
        let model = start(mac)
        #expect(model.canSamplePower)
        mac.run(30, model: model)
        #expect(!mac.sent.contains(.powerSample), "nothing until something wants it")
        model.powerBreakdown.wanted = true
        mac.run(60, every: 5, model: model)
        let asked = mac.sent.filter { $0 == .powerSample }.count
        #expect(asked >= 6 && asked <= 7, "\(asked) requests in 60 s")
        #expect(model.currentPowerSample?.cpuMilliwatts == 1234.56)
        model.powerBreakdown.wanted = false
        mac.run(60, model: model)
        #expect(mac.sent.filter { $0 == .powerSample }.count == asked)
        #expect(model.currentPowerSample == nil, "stale after a minute")
    }

    @Test func aFailedSampleLeavesTheConnectionAlone() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMetrics: true))
        let model = start(mac)
        mac.helperDown = true
        #expect(model.requestPowerSample())
        #expect(model.helper == .connected, "a sample is no judge of the link")
        #expect(model.powerBreakdown.lastError != nil && model.currentPowerSample == nil)
    }

    @Test func neverInTheSimulator() {
        let mac = FakeMac(policy: WritePolicy(powerMetrics: true))
        let model = start(mac)
        model.simulation = true
        #expect(!model.canSamplePower && !model.requestPowerSample())
    }
}
