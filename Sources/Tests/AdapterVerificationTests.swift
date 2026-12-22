import Foundation
import Testing

/// The supervised charger-off test, run against the fake SMC: faults, interruptions and recovery.
/// Nothing here touches hardware; `wait` advances a virtual clock, so minutes of phases run in microseconds.
@Suite("Charger-off verification (fake SMC)")
struct AdapterVerificationTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-verify-\(UUID().uuidString)").path
    var store: HelperStateStore { HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false) }

    /// One run's world: fake SMC, controller, a battery that reacts to CHIE, and an event trace.
    ///
    /// The battery gauge is modelled on the real unplug recording from this Mac (2026-12-17): it refreshes
    /// its current reading `gaugePeriod` seconds after its previous refresh; a plug-state change refreshes
    /// it at once, before the current has settled (modelled as keeping the previous current). Charger input (PDTR) follows the switch live. Time is virtual:
    /// `wait` advances the clock, so a 150 s phase runs in microseconds.
    final class Rig {
        let smc = FakeSMC.thisMac()
        let stop = StopRequest()
        var controller: SMCController!
        var events: [String] = []
        var readCount = 0
        var percent = 80
        var pluggedIn = true
        /// When false, the battery ignores CHIE (models a value that doesn't switch the charger off).
        var chieWorks = true
        /// Worst case for issue 5: macOS reports "not plugged in" while the charger is switched off.
        var reportsUnpluggedWhenOff = true
        /// Called on every battery reading with its 1-based index.
        var onRead: (Int) -> Void = { _ in }
        var restoreSignals = 0
        var log: [String] = []

        // Virtual clock and gauge model.
        var clock: TimeInterval = 1_800_000_000
        var gaugePeriod: TimeInterval = 60
        /// False models a gauge with no UpdateTime.
        var gaugeReportsTime = true
        /// True models the idealised gauge the first version of these tests assumed (always current).
        var instantGauge = false
        var drainMA = -1800
        lazy var gaugeTime: TimeInterval = clock - 20
        var gaugeAmp = 0
        var gaugePlugged = true

        // Charger input (PDTR).
        var inputAvailable = true
        var inputWhenOn = 15.0
        /// Overrides the live value, e.g. to model a reading that doesn't follow the switch.
        var inputOverride: Double?
        /// Models the input reading failing while the charger is off.
        var inputUnreadableWhenOff = false
        /// Models the old per-key reader: the reading on which a periodic refresh lands gets the new
        /// refresh time but the previous current (second live run, 2026-12-17).
        var tornReads = false

        init(store: HelperStateStore) {
            controller = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: .disabled,
                                       policyNote: "test", store: store, batteryPercent: { [unowned self] in percent })
            smc.beforeWrite = { [unowned self] key in events.append("write \(key)") }
        }

        var chieOff: Bool { smc.keys["CHIE"]!.bytes == [0x08] }
        var chargerFeeding: Bool { pluggedIn && !(chieWorks && chieOff) }
        var truePlugged: Bool { pluggedIn && !(chieWorks && chieOff && reportsUnpluggedWhenOff) }
        /// Models a battery that keeps draining after the charger is back on.
        var forceDrain = false
        var trueAmp: Int { chargerFeeding && !forceDrain ? 0 : drainMA }

        func refreshGauge() {
            if instantGauge { gaugeTime = clock; gaugeAmp = trueAmp; gaugePlugged = truePlugged; return }
            while clock >= gaugeTime + gaugePeriod {          // periodic refresh, counted from the last one
                gaugeTime += gaugePeriod
                gaugeAmp = trueAmp
                gaugePlugged = truePlugged
            }
            if truePlugged != gaugePlugged {                  // event refresh: flag and time, stale current
                gaugePlugged = truePlugged
                gaugeTime = clock.rounded(.down)
            }
        }

        func reading() -> BatterySnapshot? {
            readCount += 1
            events.append("read")
            onRead(readCount)
            let (oldTime, oldAmp) = (gaugeTime, gaugeAmp)
            refreshGauge()
            let torn = tornReads && gaugeTime >= oldTime + gaugePeriod
            return BatterySnapshot(percent: percent, isPluggedIn: gaugePlugged, isCharging: false,
                                   amperageMA: torn ? oldAmp : gaugeAmp,
                                   gaugeUpdatedAt: gaugeReportsTime ? Int(gaugeTime) : nil)
        }

        func input() -> Double? {
            guard inputAvailable, !(inputUnreadableWhenOff && chieOff) else { return nil }
            return inputOverride ?? (chargerFeeding ? inputWhenOn : 0)
        }

        func run() -> AdapterVerification.Report {
            let env = AdapterVerification.Environment(
                smc: smc, controller: controller, read: { [unowned self] in reading() },
                wait: { [unowned self] in clock += $0 },
                stop: stop, log: { [unowned self] in log.append($0) },
                onRestoreAttempted: { [unowned self] in restoreSignals += 1; events.append("restore-signalled") },
                now: { [unowned self] in clock }, inputPower: { [unowned self] in input() })
            return AdapterVerification(env: env).run()
        }

        var chieWrites: [[UInt8]] { smc.writes.filter { $0.key == "CHIE" }.map(\.bytes) }
        func phase(_ name: String, in r: AdapterVerification.Report) -> [AdapterVerification.Sample] {
            r.samples.filter { $0.phase == name }
        }
    }

    // MARK: Happy path and issue 5

    @Test func passesWhenTheChargerSwitchesOffAndBack() {
        let rig = Rig(store: store)
        let report = rig.run()
        #expect(report.outcome == .pass)
        #expect(report.exitCode == 0)
        #expect(report.offReadBack == [0x08], "read back right after the write (issue 2)")
        #expect(report.restoredReadBack == [0x00])
        #expect(rig.chieWrites == [[0x08], [0x00]])
        #expect(!rig.controller.hasOutstandingChanges, "record cleared after a confirmed restore")
    }

    @Test func unpluggedFlagWhileOffIsNotAFalseFail() {
        // The rig already reports "unplugged" during the off phase; make that explicit.
        let rig = Rig(store: store)
        rig.reportsUnpluggedWhenOff = true
        let report = rig.run()
        #expect(report.samples.filter { $0.phase == "charger-off" }.allSatisfy { !$0.snapshot.isPluggedIn })
        #expect(report.outcome == .pass)
    }

    @Test func realUnplugDuringTheTestIsInconclusive() {
        let rig = Rig(store: store)
        rig.onRead = { n in if n == 12 { rig.pluggedIn = false } }   // someone pulls the cable mid-test
        let report = rig.run()
        #expect(report.outcome == .inconclusive("the charger was disconnected during the test"))
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
    }

    @Test func valueThatDoesNothingIsInconclusiveAndRestored() {
        let rig = Rig(store: store)
        rig.chieWorks = false
        let report = rig.run()
        guard case .inconclusive = report.outcome else { Issue.record("expected inconclusive, got \(report.outcome)"); return }
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!rig.controller.hasOutstandingChanges)
    }

    // MARK: Stale gauge data (first live run, 2026-12-17)

    @Test func staleReadingsInTheFirstFifteenSecondsNoLongerDecideTheResult() throws {
        // The first live run judged a fixed 15 s window. With this gauge every current in that window is
        // the old 0 mA, which the old verdict read as "no drain". The fixed test waits for a fresh refresh.
        let rig = Rig(store: store)
        let report = rig.run()
        let offAt = try #require(report.offStartedAt)
        let firstFifteen = rig.phase("charger-off", in: report).filter { $0.at < offAt + 15 }
        #expect(!firstFifteen.isEmpty && firstFifteen.allSatisfy { $0.snapshot.amperageMA == 0 }, "stale, as on the real Mac")
        #expect(report.outcome == .pass)
        #expect(rig.phase("charger-off", in: report).contains {
            AdapterVerification.isFresh($0.snapshot, since: offAt) && $0.snapshot.amperageMA < -100 })
    }

    @Test func tornReadAtARefreshDoesNotDecideTheResult() throws {
        // The second live run: the restored phase ended on the reading where the refresh landed, which
        // carried the new refresh time and the old drain, so the verdict saw a drain that had stopped.
        let rig = Rig(store: store)
        rig.tornReads = true
        let report = rig.run()
        let restoredAt = try #require(report.restoredAt)
        let after = rig.phase("restored", in: report)
        #expect(after.contains { AdapterVerification.isFresh($0.snapshot, since: restoredAt) && $0.snapshot.amperageMA < -100 },
                "the torn reading happened")
        #expect(report.outcome == .pass)
    }

    @Test func aRefreshReadOnlyOnceDoesNotEndThePhase() throws {
        let rig = Rig(store: store)
        let report = rig.run()
        for (name, since) in [("charger-off", try #require(report.offStartedAt)), ("restored", try #require(report.restoredAt))] {
            let fresh = rig.phase(name, in: report).filter { AdapterVerification.isFresh($0.snapshot, since: since) }
            #expect(fresh.count >= AdapterVerification.confirmReadings, "\(name) ended on its first fresh reading")
            #expect(Set(fresh.compactMap(\.snapshot.gaugeUpdatedAt)).count == 1)
        }
    }

    @Test func latestReadingOfARefreshWins() {
        func s(_ amp: Int, _ t: Int) -> AdapterVerification.Sample {
            .init(phase: "restored", snapshot: BatterySnapshot(percent: 80, isPluggedIn: true, isCharging: false,
                                                               amperageMA: amp, gaugeUpdatedAt: t), inputW: 15, at: TimeInterval(t))
        }
        let settled = AdapterVerification.settledFresh([s(-1149, 1_005), s(-1149, 1_060), s(0, 1_060), s(0, 1_120)], since: 1_000)
        #expect(settled.map(\.snapshot.amperageMA) == [0], "1_005 isn't fresh; 1_060 settles at 0 mA; 1_120 was read once")
        // A gauge that refreshes every second: each refresh is settled by the next one, the newest isn't.
        let fast = AdapterVerification.settledFresh([s(-5, 1_060), s(-6, 1_061), s(-7, 1_062)], since: 1_000)
        #expect(fast.map(\.snapshot.amperageMA) == [-5, -6])
    }

    @Test func readerTakesEveryFieldFromOneSnapshot() throws {
        let props: [String: Any] = ["CurrentCapacity": 80, "ExternalConnected": true, "IsCharging": false,
                                    "Voltage": 12_400, "Amperage": NSNumber(value: UInt64.max - 1148),
                                    "UpdateTime": 1_797_511_314, "BatteryData": ["AppleRawMaxCapacity": 8_000]]
        let snap = try #require(BatteryReader.snapshot(properties: props, now: Date(), temperatureC: nil, adapterWatts: 96,
                                                        systemPowerW: 14.5, adapterInputW: 15.5, lowPowerMode: false))
        #expect(snap.amperageMA == -1149, "unsigned two's complement")
        #expect(snap.gaugeUpdatedAt == 1_797_511_314)
        #expect(snap.adapterInputW == 15.5 && snap.isPluggedIn)
        #expect(BatteryReader.snapshot(properties: [:], now: Date(), temperatureC: nil, adapterWatts: nil,
                                       systemPowerW: nil, adapterInputW: nil, lowPowerMode: false) == nil)
    }

    @Test func refreshTriggeredByThePlugChangeIsNotFresh() {
        // A refresh at or just after the switch samples the current before it settles, so it must not count.
        let at: TimeInterval = 1_000
        #expect(!AdapterVerification.isFresh(BatterySnapshot(percent: 80, isPluggedIn: false, isCharging: false, gaugeUpdatedAt: 1_000), since: at))
        #expect(!AdapterVerification.isFresh(BatterySnapshot(percent: 80, isPluggedIn: false, isCharging: false, gaugeUpdatedAt: 1_009), since: at))
        #expect(AdapterVerification.isFresh(BatterySnapshot(percent: 80, isPluggedIn: false, isCharging: false, gaugeUpdatedAt: 1_010), since: at))
        #expect(!AdapterVerification.isFresh(BatterySnapshot(percent: 80, isPluggedIn: false, isCharging: false), since: at))
    }

    @Test func offPhaseEndsSoonAfterOneFreshRefreshWhenInputIsReadable() throws {
        let rig = Rig(store: store)
        let report = rig.run()
        let off = rig.phase("charger-off", in: report)
        let seconds = try #require(off.last).at - (try #require(report.offStartedAt))
        #expect(report.outcome == .pass)
        #expect(seconds <= rig.gaugePeriod + 2, "charger off only until the next refresh, not the 150 s cap")
        #expect(rig.log.contains { $0.contains("fresh") })
    }

    @Test func withoutAnInputReadingTwoFreshRefreshesAreNeeded() throws {
        let rig = Rig(store: store)
        rig.inputAvailable = false
        let report = rig.run()
        #expect(report.outcome == .pass)
        let offAt = try #require(report.offStartedAt)
        #expect(AdapterVerification.freshRefreshes(rig.phase("charger-off", in: report), since: offAt) >= 2)
        #expect(rig.log.contains { $0.contains("two gauge refreshes") })
    }

    @Test func gaugeThatNeverRefreshesIsInconclusiveAndCapped() {
        let rig = Rig(store: store)
        rig.gaugePeriod = 100_000
        let report = rig.run()
        guard case .inconclusive(let why) = report.outcome else { Issue.record("expected inconclusive, got \(report.outcome)"); return }
        #expect(why.contains("didn't refresh"))
        #expect(!why.contains("doesn't"), "never claims the switch fails")
        #expect(rig.phase("charger-off", in: report).count <= AdapterVerification.phaseMaxSeconds)
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!rig.controller.hasOutstandingChanges)
    }

    @Test func gaugeWithoutARefreshTimeIsRefusedBeforeWriting() {
        let rig = Rig(store: store)
        rig.gaugeReportsTime = false
        guard case .refused(let why) = rig.run().outcome else { Issue.record("expected refusal"); return }
        #expect(why.contains("refreshed"))
        #expect(rig.smc.writes.isEmpty)
    }

    @Test func inputThatDoesNotFollowTheSwitchIsInconclusive() {
        let rig = Rig(store: store)
        rig.inputOverride = 15
        guard case .inconclusive(let why) = rig.run().outcome else { Issue.record("expected inconclusive"); return }
        #expect(why.contains("still read 15.0 W"))
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
    }

    @Test func unreadableInputWhileOffIsNotTakenAsZeroWatts() {
        let rig = Rig(store: store)
        rig.inputUnreadableWhenOff = true
        guard case .inconclusive(let why) = rig.run().outcome else { Issue.record("expected inconclusive"); return }
        #expect(why.contains("couldn't be read"))
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
    }

    @Test func disagreeingSignalsAreBothReported() {
        let stuck = Rig(store: store)
        stuck.inputOverride = 15                     // input says on, battery drains
        guard case .inconclusive(let a) = stuck.run().outcome else { Issue.record("expected inconclusive"); return }
        #expect(a.contains("15.0 W") && a.contains("-1800 mA"))

        let noDrain = Rig(store: HelperStateStore(path: dir + "/b.json", requireRootOwner: false))
        noDrain.drainMA = 0                          // input falls to 0 W, yet the battery doesn't drain
        guard case .inconclusive(let b) = noDrain.run().outcome else { Issue.record("expected inconclusive"); return }
        #expect(b.contains("fell to 1 W or less") && b.contains("no drain (0 mA)"))
    }

    @Test func inputAlreadyNearZeroBeforeTheSwitchIsInconclusive() {
        let rig = Rig(store: store)
        rig.inputWhenOn = 0.5
        guard case .inconclusive(let why) = rig.run().outcome else { Issue.record("expected inconclusive"); return }
        #expect(why.contains("before the switch"))
    }

    @Test func drainThatContinuesAfterTheRestoreIsInconclusive() {
        let rig = Rig(store: store)
        rig.onRead = { _ in if rig.chieWrites.count == 2 { rig.forceDrain = true } }
        guard case .inconclusive(let why) = rig.run().outcome else { Issue.record("expected inconclusive"); return }
        #expect(why.contains("after the restore still showed a drain"))
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
    }

    @Test func stopWhileWaitingAfterTheRestoreIsInterruptedWithTheChargerOn() {
        let rig = Rig(store: store)
        rig.onRead = { _ in if rig.chieWrites.count == 2 { rig.stop.request("signal 2") } }
        let report = rig.run()
        #expect(report.outcome == .interrupted("signal 2"))
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!rig.controller.hasOutstandingChanges)
        #expect(rig.restoreSignals == 1)
    }

    @Test func idealisedInstantGaugeStillPasses() {
        let rig = Rig(store: store)
        rig.instantGauge = true
        #expect(rig.run().outcome == .pass)
    }

    // MARK: Issue 1: preconditions, nothing written

    @Test func refusesUnlessChieReadsOn() {
        let rig = Rig(store: store)
        rig.smc.keys["CHIE"]!.bytes = [0x08]          // e.g. another battery app left it off
        let report = rig.run()
        guard case .refused(let why) = report.outcome else { Issue.record("expected refusal"); return }
        #expect(why.contains("reads 08"))
        #expect(rig.smc.writes.isEmpty)
        #expect(rig.readCount == 0, "refused before even sampling")
    }

    /// Call 1: Plateau's own held macOS limit isn't a change the charger check needs undone first.
    @Test func runsWithPlateausOwnLimitRecorded() throws {
        let rig = Rig(store: store)
        try rig.controller.recordForVerification(.macOSLimit)
        let report = rig.run()
        if case .refused(let why) = report.outcome { Issue.record("refused: \(why)") }
        #expect(!rig.phase("baseline", in: report).isEmpty)
    }

    @Test func stillRefusesOtherOutstandingChanges() throws {
        let rig = Rig(store: store)
        try rig.controller.recordForVerification(.macOSLimit)
        try rig.controller.recordForVerification(.adapter)
        let report = rig.run()
        guard case .refused = report.outcome else { Issue.record("expected refusal, got \(report.outcome)"); return }
        #expect(rig.smc.writes.isEmpty)
        #expect(rig.controller.outstandingChanges(ignoringMacOSLimit: true) == ["adapter"])
    }

    @Test func refusesWhileAnEarlierChangeIsOutstanding() throws {
        let rig = Rig(store: store)
        try rig.controller.recordForVerification(.adapter)   // as if a previous run was killed
        let report = rig.run()
        guard case .refused(let why) = report.outcome else { Issue.record("expected refusal"); return }
        #expect(why.contains("--reset"))
        #expect(rig.smc.writes.isEmpty)
    }

    @Test func refusesLowBatteryOrNoCharger() {
        let low = Rig(store: store)
        low.percent = 29
        #expect({ if case .refused = low.run().outcome { return true }; return false }())
        #expect(low.smc.writes.isEmpty)

        let unplugged = Rig(store: HelperStateStore(path: dir + "/b.json", requireRootOwner: false))
        unplugged.pluggedIn = false
        #expect({ if case .refused = unplugged.run().outcome { return true }; return false }())
        #expect(unplugged.smc.writes.isEmpty)
    }

    @Test func unsaveableRecordMeansNoWrite() {
        let rig = Rig(store: HelperStateStore(path: "/dev/null/nope/state.json", requireRootOwner: false))
        let report = rig.run()
        guard case .refused = report.outcome else { Issue.record("expected refusal, got \(report.outcome)"); return }
        #expect(rig.smc.writes.isEmpty)
    }

    // MARK: Issue 2: write and restore faults are loud

    @Test func failedOffWriteSkipsTheOffPhaseAndClearsTheRecord() {
        let rig = Rig(store: store)
        rig.smc.failWrite = { key, bytes in key == "CHIE" && bytes == [0x08] }
        let report = rig.run()
        guard case .inconclusive(let why) = report.outcome else { Issue.record("expected inconclusive"); return }
        #expect(why.contains("failed"))
        #expect(report.samples.allSatisfy { $0.phase == "baseline" }, "no off phase after a failed write")
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!rig.controller.hasOutstandingChanges, "read back at 00, so the record is cleared")
    }

    @Test func restoreWriteThatThrowsWhileKeyIsAlreadyOnClearsTheRecord() {
        // Both writes fail, so CHIE never left 00. The read-back proves it, so no stale record remains
        // to block the next run.
        let rig = Rig(store: store)
        rig.smc.failWrite = { key, _ in key == "CHIE" }
        let report = rig.run()
        guard case .inconclusive = report.outcome else { Issue.record("expected inconclusive, got \(report.outcome)"); return }
        #expect(report.restoredReadBack == [0x00])
        #expect(!rig.controller.hasOutstandingChanges)
    }

    @Test func writeAcceptedButNotTakenIsInconclusive() {
        let rig = Rig(store: store)
        rig.smc.ignoreWrite = { key, bytes in key == "CHIE" && bytes == [0x08] }
        let report = rig.run()
        #expect(report.offReadBack == [0x00])
        guard case .inconclusive(let why) = report.outcome else { Issue.record("expected inconclusive"); return }
        #expect(why.contains("read back 00"))
    }

    @Test func restoreThatThrowsIsRetriedThenReportedAsFailure() {
        let rig = Rig(store: store)
        rig.smc.failWrite = { key, bytes in key == "CHIE" && bytes == [0x00] }
        let report = rig.run()
        #expect(report.outcome == .restoreFailed([0x08]))
        #expect(report.exitCode == 3)
        #expect(rig.log.contains { $0.contains("RESTORE FAILED") && $0.contains("--reset") })
        #expect(rig.controller.hasOutstandingChanges, "record kept so --reset knows what to undo")
        #expect(rig.restoreSignals == 1, "sleep hook still released")

        // Later, --reset from a fresh process with a working SMC restores and clears it.
        rig.smc.failWrite = { _, _ in false }
        let later = SMCController(smc: rig.smc, probe: HardwareProber.probe(smc: rig.smc), policy: .disabled,
                                  policyNote: "test", store: store, batteryPercent: { 80 })
        #expect(later.rollBack(why: "manual --reset") == ["adapter re-enabled"])
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!later.hasOutstandingChanges)
    }

    @Test func restoreThatSilentlyDoesNotTakeIsCaughtByReadBack() {
        let rig = Rig(store: store)
        rig.smc.ignoreWrite = { key, bytes in key == "CHIE" && bytes == [0x00] }
        let report = rig.run()
        #expect(report.outcome == .restoreFailed([0x08]))
        #expect(rig.chieWrites == [[0x08], [0x00], [0x00]], "rollback write, then one retry")
    }

    @Test func restoreThatTakesOnTheRetrySucceeds() {
        let rig = Rig(store: store)
        var attempts = 0
        rig.smc.ignoreWrite = { key, bytes in
            guard key == "CHIE", bytes == [0x00] else { return false }
            attempts += 1
            return attempts == 1
        }
        let report = rig.run()
        #expect(report.outcome == .pass)
        #expect(report.restoredReadBack == [0x00])
        #expect(!rig.controller.hasOutstandingChanges)
    }

    // MARK: Issues 3 and 4: interruption by signal or sleep

    @Test func stopDuringOffPhaseRestoresBeforeAnyFurtherReading() {
        let rig = Rig(store: store)
        rig.onRead = { n in if n == 9 { rig.stop.request("signal 2") } }   // 4th reading of the off phase
        let report = rig.run()
        #expect(report.outcome == .interrupted("signal 2"))
        #expect(report.exitCode == 130)
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!rig.controller.hasOutstandingChanges)
        // After the reading that raised the stop, the next battery event is the restore write.
        let afterStop = rig.events.split(separator: "read", omittingEmptySubsequences: false).last ?? []
        #expect(afterStop.first == "write CHIE")
        #expect(rig.readCount == 9, "no readings between the stop and the restore")
        #expect(!report.samples.contains { $0.phase == "restored" })
    }

    @Test func stopDuringBaselineWritesNothing() {
        let rig = Rig(store: store)
        rig.onRead = { n in if n == 2 { rig.stop.request("signal 15") } }
        let report = rig.run()
        guard case .refused(let why) = report.outcome else { Issue.record("expected refusal"); return }
        #expect(why.contains("signal 15"))
        #expect(rig.smc.writes.isEmpty)
    }

    @Test func forcedSleepRestoresThenReleasesTheSleepHook() {
        let rig = Rig(store: store)
        rig.onRead = { n in if n == 7 { rig.stop.request("system going to sleep") } }
        let report = rig.run()
        #expect(report.outcome == .interrupted("system going to sleep"))
        // The hook may only let the Mac sleep after CHIE is back on.
        let restoreWrite = rig.events.lastIndex(of: "write CHIE")
        let released = rig.events.firstIndex(of: "restore-signalled")
        #expect(restoreWrite != nil && released != nil && restoreWrite! < released!)
        #expect(rig.restoreSignals == 1)
    }

    @Test func stopRequestKeepsTheFirstReason() {
        let s = StopRequest()
        s.request("signal 2")
        s.request("system going to sleep")
        #expect(s.reason == "signal 2")
    }

    @Test func killedMidTestIsRecoverableByReset() throws {
        // A SIGKILL can't be caught: simulate the state it leaves (recorded, CHIE at 08), then --reset.
        let rig = Rig(store: store)
        try rig.controller.recordForVerification(.adapter)
        try rig.smc.write("CHIE", bytes: [0x08])
        let reset = SMCController(smc: rig.smc, probe: HardwareProber.probe(smc: rig.smc), policy: .disabled,
                                  policyNote: "test", store: store, batteryPercent: { 80 })
        #expect(reset.rollBack(why: "manual --reset") == ["adapter re-enabled"])
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!reset.hasOutstandingChanges)
    }

    // MARK: Issue 6: the binary run with sudo must not be user-replaceable

    private func statMap(_ m: [String: (uid_t, mode_t)]) -> (String) -> (uid: uid_t, mode: mode_t)? {
        { p in m[p].map { (uid: $0.0, mode: $0.1) } }
    }

    @Test func userOwnedBuildFolderIsRefused() {
        let fs = statMap(["/Users/u/Plateau/build/com.plateau.helper": (501, 0o100755),
                          "/Users/u/Plateau/build": (501, 0o40755), "/Users/u/Plateau": (501, 0o40755),
                          "/Users/u": (501, 0o40750), "/Users": (0, 0o40755), "/": (0, 0o41755)])
        #expect(FileTrust.isTrustedExecutable("/Users/u/Plateau/build/com.plateau.helper", stat: fs).0 == false)
    }

    @Test func rootOwnedCopyUnderStickyVarTmpIsAllowed() {
        let fs = statMap(["/private/var/tmp/plateau-verify/com.plateau.helper": (0, 0o100755),
                          "/private/var/tmp/plateau-verify": (0, 0o40755), "/private/var/tmp": (0, 0o41777),
                          "/private/var": (0, 0o40755), "/private": (0, 0o40755), "/": (0, 0o41755)])
        #expect(FileTrust.isTrustedExecutable("/private/var/tmp/plateau-verify/com.plateau.helper", stat: fs).0)
    }

    @Test func userOwnedBinaryInRootFolderIsRefused() {
        let fs = statMap(["/private/var/tmp/v/h": (501, 0o100755), "/private/var/tmp/v": (0, 0o40755),
                          "/private/var/tmp": (0, 0o41777), "/private/var": (0, 0o40755),
                          "/private": (0, 0o40755), "/": (0, 0o41755)])
        #expect(FileTrust.isTrustedExecutable("/private/var/tmp/v/h", stat: fs).0 == false)
    }

    @Test func groupWritableFileOrFolderIsRefused() {
        let base: [String: (uid_t, mode_t)] = ["/private/var/tmp": (0, 0o41777), "/private/var": (0, 0o40755),
                                               "/private": (0, 0o40755), "/": (0, 0o41755)]
        var writableFile = base
        writableFile["/private/var/tmp/v/h"] = (0, 0o100775); writableFile["/private/var/tmp/v"] = (0, 0o40755)
        #expect(FileTrust.isTrustedExecutable("/private/var/tmp/v/h", stat: statMap(writableFile)).0 == false)

        var writableDir = base
        writableDir["/private/var/tmp/v/h"] = (0, 0o100755); writableDir["/private/var/tmp/v"] = (0, 0o40775)
        #expect(FileTrust.isTrustedExecutable("/private/var/tmp/v/h", stat: statMap(writableDir)).0 == false)
    }
}
