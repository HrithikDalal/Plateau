import Foundation
import Testing

private let mclT0 = Date(timeIntervalSince1970: 1_800_000_000)

private func limitDir() -> String {
    let d = testTempFolder.appendingPathComponent("plateau-mcl-\(UUID().uuidString)").path
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}

private func limitController(_ prefs: FakeMacOSLimit, policy: WritePolicy = WritePolicy(macOSChargeLimit: true),
                             dir: String = limitDir(), requireRoot: Bool = false) -> SMCController {
    let smc = FakeSMC.thisMac()
    return SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: policy, policyNote: "test",
                         store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: requireRoot),
                         batteryPercent: { 80 }, macOSLimit: prefs)
}

@Suite("macOS's Charge Limit: helper writes and rollback")
struct MacOSLimitControllerTests {
    @Test func offByDefaultAndNothingIsWritten() {
        let prefs = FakeMacOSLimit()
        let ctl = limitController(prefs, policy: .disabled)
        #expect(throws: HelperError.self) { try ctl.setMacOSLimit(85) }
        #expect(prefs.writes.isEmpty && !ctl.hasOutstandingChanges)
    }

    /// 75% was taken and held on this Mac on 2026-12-23, under System Settings' own 80% minimum.
    @Test func onlyTheSettableRangeIsAccepted() {
        let prefs = FakeMacOSLimit()
        let ctl = limitController(prefs)
        for bad in [0, 20, 49, 101] { #expect(throws: HelperError.self) { try ctl.setMacOSLimit(bad) } }
        #expect(prefs.writes.isEmpty && !ctl.hasOutstandingChanges)
        for good in [50, 75, 80, 100] {
            #expect(throws: Never.self) { try ctl.setMacOSLimit(good) }
            #expect(prefs.values == MCLValues(featureState: 1, limit: good))
        }
    }

    @Test func theOriginalIsOnDiskBeforeTheFirstWriteAndKeptAcrossChanges() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let dir = limitDir()
        let ctl = limitController(prefs, dir: dir)
        let store = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
        var onDiskAtWrite: HelperState?
        prefs.beforeWrite = { onDiskAtWrite = store.read().state }
        try ctl.setMacOSLimit(85)
        #expect(onDiskAtWrite?.dirty.contains("macoslimit") == true)
        #expect(onDiskAtWrite?.macOSLimitOriginal == MCLValues(featureState: 1, limit: 80))
        #expect(prefs.values == MCLValues(featureState: 1, limit: 85) && prefs.notifications == 1)
        try ctl.setMacOSLimit(90)
        #expect(store.read().state.macOSLimitOriginal == MCLValues(featureState: 1, limit: 80), "the second change keeps the first original")
    }

    @Test func restorePutsBackExactlyWhatWasThereIncludingAbsentKeys() throws {
        let prefs = FakeMacOSLimit(state: nil, limit: nil)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(85)
        #expect(ctl.restoreMacOSLimit() == .restored)
        #expect(prefs.values == MCLValues(featureState: nil, limit: nil), "keys that were absent are removed again, nothing else")
        #expect(!ctl.hasOutstandingChanges && !ctl.macOSLimitChanged)
        #expect(ctl.restoreMacOSLimit() == nil, "nothing left to restore")
    }

    @Test func startupWatchdogAndSleepLeaveTheLimitOnlyAnExplicitResetRestoresIt() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(90)
        ctl.rollBack(why: "startup")
        ctl.prepareForSleep()
        #expect(prefs.values.limit == 90, "a lasting setting, not a temporary override")
        #expect(ctl.hasOutstandingChanges)
        let restored = ctl.rollBack(why: "manual --reset", includingMacOSLimit: true)
        #expect(restored.contains("macOS charge limit restored"))
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
    }

    @Test func aCorruptRecordNeverWritesThePreferences() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        let dir = limitDir()
        try Data("not json".utf8).write(to: URL(fileURLWithPath: dir + "/helper-state.json"))
        let ctl = limitController(prefs, dir: dir)
        ctl.rollBack(why: "manual --reset", includingMacOSLimit: true)
        #expect(prefs.writes.isEmpty)
        #expect(prefs.values.limit == 90)
    }

    @Test func anUntrustedRecordIsClearedWithoutWritingItsValues() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        let dir = limitDir()
        let state = HelperState(dirty: ["macoslimit"], macOSLimitOriginal: MCLValues(featureState: 0, limit: 50))
        try JSONEncoder().encode(state).write(to: URL(fileURLWithPath: dir + "/helper-state.json"))
        // requireRoot: the file belongs to the test user, so it isn't trusted.
        let ctl = limitController(prefs, dir: dir, requireRoot: true)
        #expect(ctl.restoreMacOSLimit() == .leftAsIs("record untrusted or missing"))
        #expect(prefs.writes.isEmpty && prefs.values.limit == 90)
        #expect(!ctl.hasOutstandingChanges, "cleared, so --reset and uninstall can finish")
    }

    @Test func anUnconfirmedWriteIsUndoneByTheSameCall() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        prefs.rewriteNextWrite = MCLValues(featureState: 2, limit: 80)
        #expect(throws: MacOSLimitError.self) { try ctl.setMacOSLimit(85) }
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80), "put back to what was there just before the call")
        #expect(!ctl.macOSLimitChanged && !ctl.hasOutstandingChanges, "and the record with it")
    }

    @Test func anUndoThatFailsKeepsTheRecordForReset() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        prefs.rewriteNextWrite = MCLValues(featureState: 2, limit: 80)
        prefs.failWritesAfterNext = true
        #expect(throws: MacOSLimitError.self) { try ctl.setMacOSLimit(85) }
        #expect(ctl.hasOutstandingChanges, "a change that couldn't be undone stays on record for --reset")
        prefs.failWrites = false
        #expect(ctl.restoreMacOSLimit(force: true) == .restored)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80))
    }

    @Test func aFailedRestoreKeepsTheRecord() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(90)
        prefs.failWrites = true
        #expect(ctl.restoreMacOSLimit(force: true) == .failed)
        #expect(ctl.hasOutstandingChanges, "a restore that didn't happen stays on record for --reset")
        prefs.failWrites = false
        #expect(ctl.restoreMacOSLimit(force: true) == .restored)
    }

    /// A request that fails before writing, or whose own write is undone, never touches an
    /// earlier lift or a limit chosen in System Settings since.
    @Test func aFailedRequestNeverRestoresAnOlderOriginal() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(100)                                   // Top up lifted 80 → 100
        #expect(throws: HelperError.self) { try ctl.setMacOSLimit(45) }   // refused before writing
        #expect(prefs.values.limit == 100, "the lift stays: nothing was written")
        prefs.rewriteNextWrite = MCLValues(featureState: 2, limit: 95)
        #expect(throws: MacOSLimitError.self) { try ctl.setMacOSLimit(95) }   // written but not confirmed
        #expect(prefs.values == MCLValues(featureState: 1, limit: 100), "undone to just before this call, not to the first original")
        #expect(ctl.macOSLimitChanged, "the earlier lift is still on record")
        #expect(ctl.restoreMacOSLimit() == .restored, "and the record still knows what Plateau last wrote")
        #expect(prefs.values.limit == 80)
    }

    /// 85% was chosen in System Settings since: a pause makes it the limit to put back, unless it fails.
    @Test(arguments: [false, true]) func aTemporaryChangeOverANewerChoiceRecordsThatChoice(fails: Bool) throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(90)
        prefs.values = MCLValues(featureState: 1, limit: 85)
        if fails {
            let record = ctl.macOSLimitHold
            prefs.rewriteNextWrite = MCLValues(featureState: 2, limit: 85)
            #expect(throws: MacOSLimitError.self) { try ctl.setMacOSLimit(63, onlyOver: 85) }
            #expect(prefs.values.limit == 85 && ctl.macOSLimitHold == record)
        } else {
            try ctl.setMacOSLimit(63, onlyOver: 85)
            #expect(ctl.restoreMacOSLimit() == .restored && prefs.values.limit == 85)
        }
    }

    /// The helper dies between recording that 80% goes back over a pause's 61% and writing it. The 61% it
    /// finds afterwards is Plateau's own, not somebody's choice.
    @Test(arguments: [false, true]) func aPutBackCutShortNeverMakesThePausesLevelYours(theAppRetries: Bool) throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80), dir = tempDir()
        let file = URL(fileURLWithPath: dir + "/helper-state.json")
        let ctl = limitController(prefs, dir: dir)
        try ctl.setMacOSLimit(61, onlyOver: 80)
        var recordAtTheCrash: Data?
        prefs.beforeWrite = { recordAtTheCrash = try? Data(contentsOf: file) }
        try ctl.setMacOSLimit(80, onlyOver: 61)
        prefs.beforeWrite = nil
        try #require(recordAtTheCrash).write(to: file)
        prefs.values = MCLValues(featureState: 1, limit: 61)

        let restarted = limitController(prefs, dir: dir)
        if theAppRetries { try restarted.setMacOSLimit(80, onlyOver: 61) }
        restarted.rollBack(why: "manual --reset", includingMacOSLimit: true)
        #expect(prefs.values.limit == 80 && !restarted.hasOutstandingChanges)
    }

    /// Charge to Full Now switches the limit off and keeps its number: "off" isn't what to go back to.
    @Test func aLimitSetWhileMacOSChargesToFullKeepsTheOriginal() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(90)
        prefs.values = MCLValues(featureState: 2, limit: 90)
        try ctl.setMacOSLimit(85)
        #expect(ctl.restoreMacOSLimit() == .restored && prefs.values == MCLValues(featureState: 1, limit: 80))
    }

    @Test func aNewerChoiceMadeElsewhereIsLeftAloneByReset() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(90)
        prefs.values = MCLValues(featureState: 1, limit: 95)      // later set in System Settings
        let restored = ctl.rollBack(why: "manual --reset", includingMacOSLimit: true)
        #expect(restored.contains("macOS charge limit changed since Plateau set it: left as is"))
        #expect(prefs.values.limit == 95, "the owner's newer choice wins")
        #expect(!ctl.hasOutstandingChanges, "and the record is cleared so uninstall can finish")
    }

    private func putBack(_ ctl: SMCController, _ percent: Int) -> Bool {
        do { try ctl.setMacOSLimit(percent, onlyOver: 100); return true }
        catch HelperError.changedElsewhere { return false }
        catch { Issue.record("unexpected \(error)"); return false }
    }

    @Test func thePutBackAfterTopUpWritesWhenMacOSStillHoldsPlateaus100() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(100)
        #expect(putBack(ctl, 80))
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80))
    }

    @Test func thePutBackLeavesALimitChangedElsewhereAlone() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(100)
        prefs.values = MCLValues(featureState: 1, limit: 90)          // changed in System Settings
        let writes = prefs.writes.count
        #expect(!putBack(ctl, 80))
        #expect(prefs.writes.count == writes && prefs.values.limit == 90)
    }

    /// With no record of what Plateau wrote (undone with "Undo Plateau's change"
    /// or `--reset` mid-Top up), there is nothing of Plateau's to put back: a limit switched off in
    /// System Settings since then stays off.
    @Test func thePutBackWithNothingOnRecordWritesNothing() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(100)
        _ = ctl.restoreMacOSLimit()                                     // "Undo Plateau's change"
        prefs.values = MCLValues(featureState: 0, limit: 80)            // then switched off in System Settings
        let writes = prefs.writes.count
        #expect(!putBack(ctl, 80))
        #expect(prefs.writes.count == writes && prefs.values.featureState == 0)
    }

    /// A pause can land on exactly the limit macOS had before Plateau's first change: the record is then
    /// cleared, although Plateau's temporary limit is still there. The put-back names the value it replaces,
    /// so the limit isn't left at the pause.
    @Test func thePutBackAfterAPauseOnTheOriginalLimitStillWrites() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 77)                 // before Plateau's first change
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(90)                                       // the person's limit, set from Plateau
        try ctl.setMacOSLimit(77)                                       // paused at 77%: nothing left on record
        #expect(ctl.outstandingChanges.isEmpty)
        #expect(throws: HelperError.self) { try ctl.setMacOSLimit(90, onlyOver: 100) }
        #expect(prefs.values.limit == 77)
        try ctl.setMacOSLimit(90, onlyOver: 77)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 90))
    }

    /// Nothing but the named value is written over: a limit changed or switched off elsewhere since stays,
    /// and Plateau's own value is off the record then.
    @Test func aChangeOverAnotherValueWritesNothing() throws {
        for newer in [MCLValues(featureState: 1, limit: 85), MCLValues(featureState: 0, limit: 77)] {
            let prefs = FakeMacOSLimit(state: 1, limit: 77)
            let ctl = limitController(prefs)
            try ctl.setMacOSLimit(90)
            try ctl.setMacOSLimit(77)
            prefs.values = newer
            #expect(throws: HelperError.self) { try ctl.setMacOSLimit(90, onlyOver: 77) }
            #expect(prefs.values == newer)
        }
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs)
        try ctl.setMacOSLimit(61, onlyOver: 80)
        #expect(throws: HelperError.self) { try ctl.setMacOSLimit(90, onlyOver: 80) }
        #expect(prefs.values.limit == 61 && ctl.macOSLimitChanged, "still Plateau's own: it stays on record")
        prefs.values = MCLValues(featureState: 1, limit: 95)
        #expect(throws: HelperError.self) { try ctl.setMacOSLimit(80, onlyOver: 61) }
        #expect(prefs.values.limit == 95 && !ctl.macOSLimitChanged)
    }

    /// Every reply says what the preferences hold, refusals too; not while a setup check has its own there.
    @Test func everyReplySaysWhatThePreferencesHold() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let svc = HelperService(controller: limitController(prefs), now: mclT0)
        #expect(svc.process(HelperRequest(command: .status), now: mclT0).macOSLimitPrefs == MCLValues(featureState: 1, limit: 80))
        prefs.values = MCLValues(featureState: 2, limit: 80)
        let missed = svc.process(HelperRequest(command: .setMacOSLimit, macOSLimit: 61, macOSLimitOnlyOver: 80), now: mclT0)
        #expect(!missed.ok && missed.macOSLimitChangedElsewhere == true && missed.macOSLimitPrefs == MCLValues(featureState: 2, limit: 80))
        let set = svc.process(HelperRequest(command: .setMacOSLimit, macOSLimit: 85), now: mclT0)
        #expect(set.ok && set.macOSLimitPrefs == MCLValues(featureState: 1, limit: 85))
    }

    @Test func olderPolicyFilesStillLoadWithTheNewMechanismOff() throws {
        let old = #"{"adapterControl": true, "chargeInhibit": false, "lowPowerMode": false, "evidence": {"adapterControl": "CHIE verified"}}"#
        let here = MachineIdentity(model: "Mac16,7", osBuild: "25D125")
        let stamped = old.replacingOccurrences(of: #""evidence""#, with: #""verifiedOn": {"adapterControl": "Mac16,7 macOS 25D125"}, "evidence""#)
        let (p, note) = WritePolicy.load(data: Data(stamped.utf8), ownerUID: 0, mode: 0o644, identity: here)
        #expect(p.adapterControl && !p.macOSChargeLimit)
        #expect(note == "Policy loaded.")
        let new = #"{"macOSChargeLimit": true, "verifiedOn": {"macOSChargeLimit": "Mac16,7 macOS 25D125"}}"#
        #expect(WritePolicy.load(data: Data(new.utf8), ownerUID: 0, mode: 0o644, identity: here).0
                == WritePolicy(macOSChargeLimit: true, verifiedOn: ["macOSChargeLimit": "Mac16,7 macOS 25D125"]))
    }
}

@Suite("macOS's Charge Limit: helper requests")
struct MacOSLimitServiceTests {
    func service(_ prefs: FakeMacOSLimit, policy: WritePolicy = WritePolicy(adapterControl: true, macOSChargeLimit: true)) -> HelperService {
        HelperService(controller: limitController(prefs, policy: policy), now: mclT0)
    }

    @Test func setAndRestoreThroughRequests() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let svc = service(prefs)
        let r = svc.process(HelperRequest(command: .setMacOSLimit, macOSLimit: 90), now: mclT0)
        #expect(r.ok && r.macOSLimitChanged == true && prefs.values.limit == 90)
        #expect(!svc.process(HelperRequest(command: .setMacOSLimit), now: mclT0).ok, "missing value")
        let back = svc.process(HelperRequest(command: .restoreMacOSLimit), now: mclT0)
        #expect(back.ok && back.macOSLimitChanged == false && prefs.values.limit == 80)
    }

    @Test func aRequestsNamedValueReachesThePutBack() {
        let prefs = FakeMacOSLimit(state: 1, limit: 77)
        let svc = service(prefs)
        _ = svc.process(HelperRequest(command: .setMacOSLimit, macOSLimit: 90), now: mclT0)
        _ = svc.process(HelperRequest(command: .setMacOSLimit, macOSLimit: 77), now: mclT0)
        let r = svc.process(HelperRequest(command: .setMacOSLimit, macOSLimit: 90, macOSLimitOnlyOver: 77), now: mclT0)
        #expect(r.ok && prefs.values.limit == 90)
    }

    @Test func aFailedSetIsPutBackStraightAway() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let svc = service(prefs)
        prefs.rewriteNextWrite = MCLValues(featureState: 1, limit: 81)
        let r = svc.process(HelperRequest(command: .setMacOSLimit, macOSLimit: 85), now: mclT0)
        #expect(!r.ok)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80), "restored after the unconfirmed write")
        #expect(r.macOSLimitChanged == false)
    }

    @Test func appResetWatchdogAndShutdownDontTouchIt() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let svc = service(prefs)
        _ = svc.process(HelperRequest(command: .setMacOSLimit, macOSLimit: 95), from: 501, now: mclT0)
        _ = svc.process(HelperRequest(command: .reset), now: mclT0)
        svc.watchdogTick(now: mclT0 + 600)
        svc.willSleep()
        svc.terminate(why: "SIGTERM")
        #expect(prefs.values.limit == 95)
        #expect(prefs.writes.count == 1)
    }

    @Test func anotherUserCantChangeItWhileSomeoneHoldsControl() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let svc = service(prefs)
        _ = svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)), from: 501, now: mclT0)
        let r = svc.process(HelperRequest(command: .setMacOSLimit, macOSLimit: 90), from: 502, now: mclT0)
        #expect(!r.ok && r.error == HelperService.otherUserInControl)
        #expect(!svc.process(HelperRequest(command: .restoreMacOSLimit), from: 502, now: mclT0).ok)
        #expect(prefs.writes.isEmpty)
    }
}

@Suite("macOS's Charge Limit: the supervised check")
struct MacOSLimitVerificationTests {
    func run(_ prefs: FakeMacOSLimit, dir: String = limitDir(), stopAfterWrites: Int? = nil,
             stopWhenCharging: Bool = false, battery: FakeLimitBattery? = nil, chlt: Bool = false,
             reading: (() -> SystemChargeLimit)? = nil, allowNoLimit: Bool = true,
             onWait: ((FakeLimitBattery) -> Void)? = nil) -> (MacOSLimitVerification.Report, [String], SMCController) {
        let ctl = limitController(prefs, policy: .disabled, dir: dir)
        let stop = StopRequest()
        let bat = battery ?? FakeLimitBattery(prefs)
        var lines: [String] = []
        let env = MacOSLimitVerification.Environment(
            controller: ctl, readLimit: reading ?? { prefs.limitReading },
            wait: { s in
                bat.clock += s
                if let n = stopAfterWrites, prefs.writes.count >= n { stop.request("signal 2") }
                if stopWhenCharging, bat.charging { stop.request("signal 2") }
                onWait?(bat)
            },
            stop: stop, log: { lines.append($0) },
            readCHLT: { chlt ? String(format: "%02x 05 05", prefs.reported ?? 0) : nil },
            readBattery: { bat.reading() }, inputPower: { bat.inputW }, now: { bat.clock }, allowNoLimit: allowNoLimit)
        return (MacOSLimitVerification(env: env).run(), lines, ctl)
    }

    /// 2026-12-28 on this Mac: 2.5 minutes into the restore watch a busy Mac took more than the charger
    /// gave (-357 mA, then -1131 mA). The check called that "charging stopped" and gave up a minute later;
    /// macOS took the limit back on its own a few minutes after. With and without a charger reading, and for
    /// a moment at rest as the load passes by.
    @Test(arguments: [(-357, 60.0), (-1131, nil), (20, 60.0)] as [(Int, Double?)])
    func aBusyMacWhileTheLimitGoesBackDoesntEndTheCheck(mA: Int, inputW: Double?) {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery.likeThisMac(prefs, secondsPerPercent: 480)
        bat.inputW = inputW
        var restoredAt: TimeInterval?
        prefs.beforeWrite = { if prefs.writes.count == 1 { restoredAt = bat.clock } }
        // Out of the battery for one or two refreshes, then charging again; at rest for less than the grace.
        bat.load = { t in restoredAt.flatMap { t > $0 + 100 && t < $0 + (mA > 0 ? 160 : 280) ? mA : nil } }
        let (r, lines, ctl) = run(prefs, battery: bat)
        #expect(lines.contains { $0.contains("battery 80% \(mA) mA") }, "the load was seen")
        #expect(r.outcome == .pass, "\(r.outcome)")
        #expect(prefs.reported == 80 && !ctl.hasOutstandingChanges)
    }

    /// macOS running the Mac on its battery (the charger's input near 0) is a real stop: a limit it still
    /// doesn't take then is reported, as before.
    @Test func aRealDrainStillCountsAsStopped() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        prefs.dropsPending = true
        let bat = FakeLimitBattery.likeThisMac(prefs, secondsPerPercent: nil)
        bat.load = { _ in prefs.writes.count >= 2 ? -1_700 : nil }
        let (r, _, _) = run(prefs, battery: bat, onWait: { b in b.inputW = prefs.writes.count >= 2 ? 0.2 : 60 })
        #expect(r.outcome == .restoreNotApplied("macOS still reports 90% after charging stopped (-1700 mA)"))
    }

    /// The Mac uses all the charger gives, so no charge is ever seen: cut short and run again later, not
    /// failed. With the charger's input near 0 it's macOS not charging, which is a finding.
    @Test func aMacTooBusyToChargeEndsAsCutShortNotFailed() {
        func outcome(inputW: Double?) -> (MacOSLimitVerification.Report, FakeMacOSLimit, SMCController) {
            let prefs = FakeMacOSLimit(state: 1, limit: 80)
            let bat = FakeLimitBattery(prefs)
            bat.inputW = inputW
            bat.load = { _ in prefs.writes.isEmpty ? nil : -900 }
            let (r, _, ctl) = run(prefs, battery: bat)
            return (r, prefs, ctl)
        }
        let (busy, prefs, ctl) = outcome(inputW: 60)
        #expect(busy.outcome == .interrupted(MacOSLimitVerification.busyNote))
        #expect(SetupCheckOutcome(busy) == .stopped("the Mac was using more power than the charger gives"))
        #expect(prefs.reported == 80 && prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges, "put back all the same")
        guard case .inconclusive = outcome(inputW: 0.2).0.outcome else { Issue.record("a drain is a finding"); return }
        guard case .inconclusive = outcome(inputW: nil).0.outcome else { Issue.record("no charger reading: as before"); return }
    }

    @Test func passesWhenMacOSFollowsThePreferencesAndTheBatteryFollowsMacOS() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (r, lines, ctl) = run(prefs)
        #expect(r.outcome == .pass && r.exitCode == 0 && r.target == 90)
        #expect(prefs.writes == [MCLValues(featureState: 1, limit: 90), MCLValues(featureState: 1, limit: 80)])
        #expect(prefs.reported == 80 && !ctl.hasOutstandingChanges)
        #expect(lines.contains("charging: 1500 mA on a fresh gauge reading"))
        #expect(lines.contains("not charging: 0 mA on a fresh gauge reading"))
    }

    /// An unplug while the check waits for charging to stop reads as −800 mA, which is "not
    /// charging". Every reading in the phase must have the charger connected.
    @Test func anUnplugWhileWaitingForChargingToStopIsInconclusive() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery(prefs)
        let (r, _, ctl) = run(prefs, battery: bat, onWait: { b in if prefs.writes.count >= 2 { b.plugged = false } })
        #expect(r.outcome == .inconclusive(MacOSLimitVerification.unpluggedNote))
        #expect(prefs.values.limit == 80 && !ctl.hasOutstandingChanges)
    }

    /// An unplug and replug inside one gauge refresh: the plug flag comes back before the deciding
    /// reading, but the refresh taken while unplugged shows a drain. Here the battery never stops
    /// charging, so only the unplug could have made the phase look finished.
    @Test func anUnplugAndReplugWithinOneRefreshStillCounts() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery(prefs)
        bat.keepsCharging = true
        var unpluggedAt: TimeInterval?
        let (r, _, _) = run(prefs, battery: bat, onWait: { b in
            guard prefs.writes.count >= 2 else { return }
            if unpluggedAt == nil, b.clock + 2 >= b.gaugeTime + b.period { unpluggedAt = b.clock; b.plugged = false }
            if let t = unpluggedAt, b.clock >= t + 4 { b.plugged = true }
        })
        #expect(r.outcome == .inconclusive(MacOSLimitVerification.unpluggedNote), "not a PASS from a drain")
    }

    @Test func anUnplugWhileWaitingForChargingToStartIsInconclusiveAndStillRestores() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery(prefs)
        let (r, _, ctl) = run(prefs, battery: bat, onWait: { b in if prefs.writes.count == 1 { b.plugged = false } })
        #expect(r.outcome == .inconclusive(MacOSLimitVerification.unpluggedNote))
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges, "the original values are back")
    }

    @Test func runsEvenThoughThePolicyIsOff() {
        let prefs = FakeMacOSLimit(state: 1, limit: 85)
        let bat = FakeLimitBattery(prefs)
        bat.percent = 85
        let (r, _, _) = run(prefs, battery: bat)
        #expect(r.outcome == .pass && r.target == 95, "10 points above 85%")
    }

    @Test func aReportedLimitWithoutAChargingResponseIsInconclusive() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery(prefs)
        bat.respondsToLimit = false
        let (r, lines, ctl) = run(prefs, battery: bat)
        #expect(r.outcome == .inconclusive("macOS reported 90%, but the battery didn't start charging within 240 s (last fresh reading 0 mA)"))
        #expect(r.exitCode == 2)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
        #expect(lines.contains("preferences restored and read back"))
    }

    /// macOS holds a battery a point or two under its limit without charging. From there the battery
    /// rightly charges on up to the limit after the restore, so the wait for it to stop grows with
    /// each point it started under (this Mac charges about a point every 85 s; the fake, every 180 s).
    @Test func aStartUnderTheLimitPassesOnceChargingReachesIt() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery.likeThisMac(prefs, secondsPerPercent: 180)
        bat.percent = 77
        let (r, lines, ctl) = run(prefs, battery: bat)
        #expect(r.outcome == .pass)
        #expect(lines.contains("waiting for the charging to stop (up to 780 s) …"))
        #expect(bat.percent == 80 && !bat.charging)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
    }

    @Test func fromUnderTheLimitChargingThatNeverStopsIsStillInconclusive() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery(prefs)
        bat.percent = 78
        bat.keepsCharging = true
        let (r, _, ctl) = run(prefs, battery: bat)
        #expect(r.outcome == .inconclusive("the original limit is back, but the battery was still charging 600 s later (last fresh reading 1500 mA)"))
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
    }

    @Test func fromTheLimitTheStopWaitIsUnchanged() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (r, lines, _) = run(prefs)
        #expect(r.outcome == .pass)
        #expect(lines.contains("waiting for the charging to stop (up to 240 s) …"))
    }

    @Test func chargingThatDoesntStopAfterTheRestoreIsInconclusive() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery(prefs)
        bat.keepsCharging = true
        let (r, _, ctl) = run(prefs, battery: bat)
        #expect(r.outcome == .inconclusive("the original limit is back, but the battery was still charging 240 s later (last fresh reading 1500 mA)"))
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
    }

    @Test func anOldChargingCurrentDoesntCount() {
        // The gauge refreshes only every 5 minutes, so nothing fresh arrives within the wait.
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery(prefs)
        bat.period = 300
        let (r, _, _) = run(prefs, battery: bat)
        #expect(r.outcome == .inconclusive("macOS reported 90%, but the battery didn't start charging within 240 s (no fresh gauge reading)"))
    }

    @Test func aChargingReadingCountsOnlyFromARefreshWellAfterTheRaise() {
        // The battery was already charging, but the gauge last refreshed just before that: it shows 0 mA
        // at the start and refreshes 59 s in, two seconds after the raise. That refresh is too early
        // to show macOS's response, so it mustn't decide anything.
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery(prefs)
        bat.charging = true
        bat.keepsCharging = true
        bat.gaugeTime = bat.clock - 57
        let (_, lines, _) = run(prefs, battery: bat)
        guard let i = lines.firstIndex(where: { $0.hasPrefix("charging:") }) else { Issue.record("no charging line"); return }
        #expect(lines[i - 1].hasSuffix("fresh"), "decided by a fresh refresh: \(lines[i - 1])")
        #expect(lines[..<i].filter { $0.hasPrefix("  raised") && $0.contains("1500 mA") }.count >= 2,
                "the early refresh was seen and passed over")
    }

    @Test func inconclusiveWhenMacOSIgnoresThePreferences() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        prefs.powerAgentFollows = false
        let (r, lines, ctl) = run(prefs)
        #expect(r.outcome == .inconclusive("macOS still reports 80% after 30 s"))
        #expect(r.exitCode == 2)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
        #expect(lines.contains("preferences restored and read back"))
    }

    @Test func aStopRestoresAndReportsInterrupted() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        prefs.powerAgentFollows = false          // keep it polling so the stop lands mid-watch
        let (r, _, ctl) = run(prefs, stopAfterWrites: 1)
        #expect(r.outcome == .interrupted("signal 2") && r.exitCode == 130)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
        #expect(ctl.checkRestore == nil, "the preferences hold the original again: nothing for start-up to put back")
    }

    @Test func aStopWhileChargingRestoresAndReportsInterrupted() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (r, _, ctl) = run(prefs, stopWhenCharging: true)
        #expect(r.outcome == .interrupted("signal 2"))
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
    }

    /// A check run while Plateau holds macOS's limit starts from that limit, puts exactly it
    /// back, and keeps the person's own original on record for a later put-back.
    @Test func checkFromPlateausLimitKeepsThePersonsOriginal() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 85)
        let dir = limitDir()
        let held = HelperState(dirty: ["macoslimit"], macOSLimitOriginal: MCLValues(featureState: 1, limit: 80),
                               macOSLimitWritten: MCLValues(featureState: 1, limit: 85))
        try JSONEncoder().encode(held).write(to: URL(fileURLWithPath: dir + "/helper-state.json"))
        let bat = FakeLimitBattery(prefs)
        bat.percent = 86
        let (r, _, ctl) = run(prefs, dir: dir, battery: bat)
        #expect(r.outcome == .pass && r.target == 95)
        #expect(prefs.writes == [MCLValues(featureState: 1, limit: 95), MCLValues(featureState: 1, limit: 85)])
        #expect(prefs.reported == 85)
        let after = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false).read().state
        #expect(after.dirty == ["macoslimit"])
        #expect(after.macOSLimitOriginal?.limit == 80)
        #expect(after.macOSLimitWritten?.limit == 85)
        #expect(ctl.outstandingChanges(ignoringMacOSLimit: true).isEmpty)
    }

    // MARK: The no-limit form

    /// No limit on: plugged in and charging at `percent`, `ma` into the battery.
    func noLimitRig(percent: Int = 88, ma: Int = 200) -> (FakeMacOSLimit, FakeLimitBattery) {
        let prefs = FakeMacOSLimit(state: 0, limit: 80)
        let bat = FakeLimitBattery(prefs)
        bat.percent = percent
        bat.charging = ma >= MacOSLimitVerification.chargingMA
        bat.gaugeAmp = ma
        return (prefs, bat)
    }

    @Test func noLimitPassesWhenChargingStopsThenResumes() {
        let (prefs, bat) = noLimitRig()
        let (r, lines, ctl) = run(prefs, battery: bat)
        #expect(r.outcome == .pass && r.form == .noLimit && r.target == 80)
        #expect(prefs.writes == [MCLValues(featureState: 1, limit: 80), MCLValues(featureState: 0, limit: 80)])
        #expect(prefs.values == MCLValues(featureState: 0, limit: 80) && prefs.reported == nil)
        #expect(!ctl.hasOutstandingChanges)
        #expect(lines.contains("not charging: 0 mA on a fresh gauge reading"))
        #expect(lines.contains("charging: 1500 mA on a fresh gauge reading"))
    }

    /// This Mac on 2026-12-23: the slider at 100% (state 2), charging at 86%. macOS took the 80% only at
    /// the next percent, after the 30 s this check then allowed.
    @Test func noLimitWaitsForTheNextPercentWhileCharging() {
        let prefs = FakeMacOSLimit(state: 2, limit: 80)
        let bat = FakeLimitBattery.likeThisMac(prefs)
        bat.percent = 86
        bat.charging = true
        bat.gaugeAmp = 3_570
        let (r, _, ctl) = run(prefs, battery: bat)
        #expect(r.outcome == .pass && r.form == .noLimit)
        #expect(prefs.values == MCLValues(featureState: 2, limit: 80) && prefs.reported == nil)
        #expect(!ctl.hasOutstandingChanges)
    }

    @Test func noLimitThatMacOSNeverTakesIsInconclusiveAndRestored() {
        let prefs = FakeMacOSLimit(state: 2, limit: 80)
        let bat = FakeLimitBattery.likeThisMac(prefs)
        prefs.dropsPending = true
        bat.percent = 86
        bat.charging = true
        bat.gaugeAmp = 3_570
        let (r, _, ctl) = run(prefs, battery: bat)
        guard case .inconclusive(let why) = r.outcome else { Issue.record("expected inconclusive, got \(r.outcome)"); return }
        #expect(why.contains("86% to 87%"), "\(why)")
        #expect(prefs.values == MCLValues(featureState: 2, limit: 80) && !ctl.hasOutstandingChanges)
    }

    @Test func aStopWhileNoLimitWaitsForThePercentRestores() {
        let prefs = FakeMacOSLimit(state: 2, limit: 80)
        let bat = FakeLimitBattery.likeThisMac(prefs)
        bat.percent = 86
        bat.charging = true
        bat.gaugeAmp = 3_570
        let (r, _, ctl) = run(prefs, stopAfterWrites: 1, battery: bat)
        #expect(r.exitCode == 130)
        #expect(prefs.values == MCLValues(featureState: 2, limit: 80) && !ctl.hasOutstandingChanges)
    }

    @Test func noLimitRefusesBelow85() {
        let (prefs, bat) = noLimitRig(percent: 84)
        let (r, _, _) = run(prefs, battery: bat)
        guard case .refused(let why) = r.outcome else { Issue.record("expected refused, got \(r.outcome)"); return }
        #expect(why.contains("85%"))
        #expect(prefs.writes.isEmpty)
    }

    @Test func noLimitRefusesWhenNotCharging() {
        let (prefs, bat) = noLimitRig(ma: 40)
        let (r, _, _) = run(prefs, battery: bat)
        guard case .refused = r.outcome else { Issue.record("expected refused, got \(r.outcome)"); return }
        #expect(prefs.writes.isEmpty)
    }

    @Test func noLimitInconclusiveWithoutTheStop() {
        let (prefs, bat) = noLimitRig()
        bat.keepsCharging = true
        let (r, _, ctl) = run(prefs, battery: bat)
        guard case .inconclusive = r.outcome else { Issue.record("expected inconclusive, got \(r.outcome)"); return }
        #expect(prefs.values == MCLValues(featureState: 0, limit: 80) && !ctl.hasOutstandingChanges)
    }

    /// An unplug ends the check restore-first, as the unplug note the setup record
    /// turns into "plug in the charger".
    @Test func noLimitUnpluggedMidwayRestoresFirst() {
        let (prefs, bat) = noLimitRig()
        let (r, _, ctl) = run(prefs, battery: bat, onWait: { b in if prefs.writes.count == 1 { b.plugged = false } })
        #expect(r.outcome == .inconclusive(MacOSLimitVerification.unpluggedNote))
        #expect(prefs.values == MCLValues(featureState: 0, limit: 80) && !ctl.hasOutstandingChanges)
    }

    @Test func noLimitNotOfferedUnlessAllowed() {
        let (prefs, bat) = noLimitRig()
        let (r, _, _) = run(prefs, battery: bat, allowNoLimit: false)
        guard case .refused(let why) = r.outcome else { Issue.record("expected refused, got \(r.outcome)"); return }
        #expect(why.contains("limit"))
        #expect(prefs.writes.isEmpty)
    }

    // MARK: A check's restore is followed to the end

    /// The helper killed mid-check leaves the raised limit and the marker; start-up
    /// puts back what the check found.
    @Test func startUpRestoresAnInterruptedCheck() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        let dir = limitDir()
        let killed = HelperState(dirty: ["macoslimit"], macOSLimitOriginal: MCLValues(featureState: 1, limit: 80),
                                 macOSLimitWritten: MCLValues(featureState: 1, limit: 90),
                                 checkRestore: MCLValues(featureState: 1, limit: 80))
        try JSONEncoder().encode(killed).write(to: URL(fileURLWithPath: dir + "/helper-state.json"))
        let ctl = limitController(prefs, policy: .disabled, dir: dir)
        _ = ctl.rollBack(why: "startup")
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80))
        #expect(prefs.notifications == 1)
        #expect(!ctl.hasOutstandingChanges)
        #expect(ctl.checkRestore == nil, "closed once the preferences read back: not re-applied at every start")
    }

    /// A marker the preferences already hold has nothing left to do: closed, nothing written.
    @Test func startUpClosesAMarkerThePreferencesAlreadyHold() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let dir = limitDir()
        try JSONEncoder().encode(HelperState(checkRestore: MCLValues(featureState: 1, limit: 80)))
            .write(to: URL(fileURLWithPath: dir + "/helper-state.json"))
        let ctl = limitController(prefs, policy: .disabled, dir: dir)
        _ = ctl.rollBack(why: "startup")
        #expect(prefs.writes.isEmpty && ctl.checkRestore == nil)
    }

    /// The follow-up runs from the check's `.restoring` record, not a marker: it waits until
    /// macOS reports what the preferences hold.
    @Test func followNeedsNoMarker() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = limitController(prefs, policy: .disabled, dir: limitDir())
        var reports = [90, 90, 80]
        func next() -> SystemChargeLimit {
            SystemChargeLimit(.limits([.init(soc: reports.removeFirst(), reason: "manualChargeLimit", terminated: false, drain: true)]))
        }
        #expect(ctl.followCheckRestore(readLimit: next) == false)
        #expect(ctl.followCheckRestore(readLimit: next) == false)
        #expect(ctl.followCheckRestore(readLimit: next) == true)
        #expect(prefs.writes.isEmpty)
    }

    /// A limit chosen in System Settings after the check wins over the check's restore.
    @Test func startUpLeavesANewerChoiceAlone() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 85)
        let dir = limitDir()
        let killed = HelperState(dirty: ["macoslimit"], macOSLimitOriginal: MCLValues(featureState: 1, limit: 80),
                                 macOSLimitWritten: MCLValues(featureState: 1, limit: 90),
                                 checkRestore: MCLValues(featureState: 1, limit: 80))
        try JSONEncoder().encode(killed).write(to: URL(fileURLWithPath: dir + "/helper-state.json"))
        let ctl = limitController(prefs, policy: .disabled, dir: dir)
        _ = ctl.rollBack(why: "startup")
        #expect(prefs.writes.isEmpty && ctl.checkRestore == nil)
    }

    @Test func followUntilMacOSTakesIt() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let dir = limitDir()
        try JSONEncoder().encode(HelperState(checkRestore: MCLValues(featureState: 1, limit: 80)))
            .write(to: URL(fileURLWithPath: dir + "/helper-state.json"))
        let ctl = limitController(prefs, policy: .disabled, dir: dir)
        var reports = [90, 90, 80]
        func next() -> SystemChargeLimit {
            SystemChargeLimit(.limits([.init(soc: reports.removeFirst(), reason: "manualChargeLimit", terminated: false, drain: true)]))
        }
        #expect(ctl.followCheckRestore(readLimit: next) == false)
        #expect(ctl.checkRestore == nil, "the preferences hold it: the marker is closed")
        #expect(ctl.followCheckRestore(readLimit: next) == false)
        #expect(ctl.followCheckRestore(readLimit: next) == true)
        #expect(prefs.writes.isEmpty)
    }

    /// The check marks what it found before its first write and clears the mark once macOS reports it.
    @Test func theCheckMarksItsRestoreUntilMacOSReportsIt() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        var markedDuringWrite: MCLValues?
        var ctlRef: SMCController?
        prefs.beforeWrite = { if markedDuringWrite == nil { markedDuringWrite = ctlRef?.checkRestore } }
        let dir = limitDir()
        ctlRef = limitController(prefs, policy: .disabled, dir: dir)
        let (r, _, ctl) = run(prefs, dir: dir)
        #expect(r.outcome == .pass)
        #expect(markedDuringWrite == MCLValues(featureState: 1, limit: 80))
        #expect(ctl.checkRestore == nil)
    }

    @Test func refusesWithAnOutstandingChangeOrAnUnreadableLimit() throws {
        let prefs = FakeMacOSLimit()
        let dir = limitDir()
        try JSONEncoder().encode(HelperState(dirty: ["adapter"])).write(to: URL(fileURLWithPath: dir + "/helper-state.json"))
        let (r, _, _) = run(prefs, dir: dir)
        guard case .refused = r.outcome else { Issue.record("expected refused, got \(r.outcome)"); return }
        let (u, _, _) = run(prefs, reading: { SystemChargeLimit(.unknown("pmset timed out")) })
        #expect(u.outcome == .refused("can't read macOS's current limit (pmset timed out)"))
        #expect(prefs.writes.isEmpty)
    }

    @Test func refusesWhenThePreferencesDontHoldTheLimitMacOSReports() {
        for (state, limit, reported) in [(nil, nil, 80), (1, 90, 80), (2, 80, 80), (1, 80, nil)] as [(Int?, Int?, Int?)] {
            let prefs = FakeMacOSLimit(state: state, limit: limit)
            prefs.reported = reported
            let (r, lines, _) = run(prefs)
            guard case .refused(let why) = r.outcome else { Issue.record("expected refused for \(state as Any)/\(limit as Any)/\(reported as Any)"); continue }
            #expect(why.hasPrefix("the preferences don't hold the limit macOS reports"))
            #expect(prefs.writes.isEmpty)
            #expect(lines.contains { $0.hasPrefix("preferences now:") }, "the values are logged as the finding")
        }
    }

    @Test func refusesWhenTheBatteryCouldntShowAResponse() {
        let cases: [(String, (FakeMacOSLimit, FakeLimitBattery) -> Void, String)] = [
            ("limit too high", { p, _ in p.values = MCLValues(featureState: 1, limit: 95); p.reported = 95 },
             "macOS's limit is 95%; the check needs it at 90% or below so it can raise it by 10"),
            ("unplugged", { _, b in b.plugged = false }, "plug in the charger first"),
            ("too far below the limit", { _, b in b.percent = 76 },
             "battery at 76%: it needs to be at 77% or above (at most 3 points under macOS's 80% limit), so charging is expected to stop again once the limit is restored"),
            ("too full", { _, b in b.percent = 86 },
             "battery at 86%: it needs to be at 85% or below so charging is expected to start at a 90% limit"),
            ("already charging", { _, b in b.charging = true; b.clock += 60 },
             "the battery is already charging (1500 mA), so the check couldn't tell a response apart"),
            ("no gauge time", { _, b in b.gaugeReportsTime = false },
             "the battery gauge doesn't report when it last refreshed, so fresh readings couldn't be told from old ones"),
        ]
        for (name, setUp, expected) in cases {
            let prefs = FakeMacOSLimit(state: 1, limit: 80)
            let bat = FakeLimitBattery(prefs)
            bat.keepsCharging = true                  // so "already charging" survives the gauge refresh
            setUp(prefs, bat)
            let (r, _, _) = run(prefs, battery: bat)
            #expect(r.outcome == .refused(expected), "\(name)")
            #expect(prefs.writes.isEmpty, "\(name)")
        }
    }

    @Test func logsEveryEntryAndCHLTAtEachStage() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (r, lines, _) = run(prefs, chlt: true)
        #expect(r.outcome == .pass)
        #expect(lines.contains("CHLT before: 50 05 05"))
        #expect(lines.contains("CHLT at 90%: 5a 05 05"))
        #expect(lines.contains("CHLT after: 50 05 05"))
        #expect(lines.contains { $0.hasPrefix("  +0 s: [90% manualChargeLimit]") })
        #expect(lines.contains { $0.hasPrefix("  raised plugged=yes current=1500 mA") && $0.hasSuffix("fresh") })
    }

    @Test func ifTheChangeCantBeRecordedNothingIsWrittenAndNoRestoreIsClaimed() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        // A state folder under /dev/null can't be created, so the record can't be saved.
        let (r, _, _) = run(prefs, dir: "/dev/null/plateau")
        #expect(prefs.writes.isEmpty)
        // The check's restore marker is the first thing saved, so it stops there, before any write.
        guard case .refused(let why) = r.outcome else { Issue.record("expected refused, got \(r.outcome)"); return }
        #expect(why.hasPrefix("the check's restore couldn't be recorded"))
        #expect(r.exitCode == 1, "not RESTORE FAILED: nothing was changed")
    }

    @Test func aRestoreThatDoesntTakeIsReportedAsNotTaken() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        var calls = 0
        // macOS reports the target, then never goes back to 80%.
        let (r, lines, _) = run(prefs, reading: {
            calls += 1
            return calls == 1 ? prefs.limitReading
                : SystemChargeLimit(.limits([.init(soc: 90, reason: "manualChargeLimit", terminated: false, drain: true)]))
        })
        guard case .restoreNotApplied(let why) = r.outcome else { Issue.record("got \(r.outcome)"); return }
        #expect(why.hasPrefix("macOS still reports 90% after charging stopped"))
        #expect(r.exitCode == 4)
        #expect(!lines.contains { $0.contains("run --reset") || $0.contains("Run --reset") },
                "the record is cleared, so --reset isn't the advice")
        #expect(lines.contains { $0.contains("System Settings → Battery") })
    }

    // What happened on this Mac on 2026-12-18: the raise was taken at once (not charging); the
    // restore, written while charging, only when the battery reached 81%, about 4 minutes later.

    @Test func aRestoreTakenAtTheNextPercentPasses() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery.likeThisMac(prefs)
        let (r, lines, ctl) = run(prefs, battery: bat)
        #expect(r.outcome == .pass && r.exitCode == 0)
        #expect(prefs.reported == 80 && bat.percent == 81 && !bat.charging && !ctl.hasOutstandingChanges)
        #expect(lines.contains { $0.hasPrefix("macOS reports 80% again (after about") && $0.hasSuffix("; the battery went from 80% to 81%)") })
        #expect(lines.contains("not charging: 0 mA on a fresh gauge reading"))
        // Logged on change only, not every 2 s for four minutes.
        #expect(lines.filter { $0.contains("battery 80% 1500 mA") }.count <= 6)
    }

    @Test func aRestoreStillNotTakenAMinuteAfterTheNextPercentIsNotTaken() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        prefs.dropsPending = true
        let bat = FakeLimitBattery.likeThisMac(prefs)
        let (r, lines, ctl) = run(prefs, battery: bat)
        #expect(r.outcome == .restoreNotApplied("macOS still reports 90% after the battery went from 80% to 81%") && r.exitCode == 4)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
        #expect(lines.contains { $0.contains("--reset won't help") })
    }

    @Test func noPercentChangeWithinTheCapIsUnconfirmedNotAFailure() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery.likeThisMac(prefs, secondsPerPercent: nil)
        var restoredAt: TimeInterval?
        prefs.beforeWrite = { if prefs.writes.count == 1 { restoredAt = bat.clock } }
        let (r, lines, ctl) = run(prefs, battery: bat)
        #expect(bat.clock - (restoredAt ?? 0) <= MacOSLimitVerification.restoreCapSeconds + 2, "the cap really ends the wait")
        #expect(r.outcome == .restoreUnconfirmed("600 s passed without the battery's percent changing; macOS still reported 90%"))
        #expect(r.exitCode == 5)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
        #expect(lines.contains { $0.contains("Check with --macos-limit") })
    }

    @Test func aStopWhileWaitingForTheRestoreEndsPromptly() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery.likeThisMac(prefs)
        var restoredAt: TimeInterval?
        prefs.beforeWrite = { if prefs.writes.count == 1 { restoredAt = bat.clock } }
        let (r, lines, ctl) = run(prefs, stopAfterWrites: 2, battery: bat)
        #expect(r.outcome == .interrupted("signal 2") && r.exitCode == 130)
        #expect(bat.clock - (restoredAt ?? 0) <= 4, "one poll, not the ten-minute cap")
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
        #expect(lines.contains { $0.hasPrefix("Stopped while waiting: the preferences hold 80% again") })
        // A marker left here re-wrote 80% at every later start, over any limit set since.
        #expect(ctl.checkRestore == nil)
    }

    @Test func anUnplugWhileWaitingForTheRestoreIsUnconfirmed() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let bat = FakeLimitBattery.likeThisMac(prefs, secondsPerPercent: nil)
        let (r, _, ctl) = run(prefs, battery: bat, onWait: { b in if prefs.writes.count >= 2 { b.plugged = false } })
        #expect(r.outcome == .restoreUnconfirmed("the charger was unplugged; macOS still reported 90%") && r.exitCode == 5)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && !ctl.hasOutstandingChanges)
        // As a setup check this is "plug in the charger", tried again later, never a
        // failure (on battery macOS reports no limit, so following it would end as "late").
        #expect(SetupCheckOutcome(r) == SetupCheckOutcome.unplugged)
    }
}

@Suite("macOS's Charge Limit: set from the app, end to end")
@MainActor
struct MacOSLimitAppWiringTests {
    func start(_ prefs: FakeMacOSLimit, policy: WritePolicy = WritePolicy(adapterControl: true, macOSChargeLimit: true)) -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: policy, macOSLimit: prefs)
        let model = mac.launch(limit: prefs)
        return (mac, model)
    }

    @Test func settingTheLimitGoesToMacOSAndShowsAsPendingUntilMacOSReportsIt() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        prefs.powerAgentFollows = false               // macOS picks it up a little later
        let (mac, model) = start(prefs)
        #expect(model.canSetMacOSLimit && model.feature(.chargeLimit)?.state == .works)
        model.setLimit(90)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 90))
        #expect(model.limitInForce == 90, "shown straight away as pending")
        #expect(model.settings.chargeLimit == 90, "Plateau's own setting follows")
        #expect(model.canUndoLimitChange)
        prefs.reported = 90                           // macOS's power agent catches up
        mac.run(5, model: model)
        #expect(model.macOSLimit == 90 && model.pendingMacOSLimit == nil)
        #expect(model.lastActionMessage == nil)
    }

    @Test func beforeTheLimitCheckPassesHeatProtectionSwitchesTheChargerOff() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs, policy: WritePolicy(adapterControl: true))
        #expect(model.canUse(.heatProtection))
        model.settings.heatProtectionEnabled = true
        model.settings.maxTemperatureC = 35
        mac.level.percent = 60
        mac.charging = true
        mac.amperageMA = 3000
        mac.temperatureC = 36
        mac.run(10, model: model)
        #expect(mac.chargerOff)
        #expect(model.requested.mode == .heatPaused)
        #expect(!model.notices.contains { $0.contains("pause charging") }, "the charger being off is the pause")
    }

    /// A warm battery charging at 60%, with heat protection on.
    private func warm(_ mac: FakeMac, _ model: AppModel) {
        model.settings.heatProtectionEnabled = true
        model.settings.maxTemperatureC = 35
        mac.level.percent = 60
        mac.charging = true
        mac.amperageMA = 3000
        mac.temperatureC = 37
    }

    /// One request that gets no reply during the charging window after a heat pause: the window still
    /// runs its 5 minutes, instead of a new pause starting as soon as the helper answers again.
    @Test func aDroppedReplyDoesntCutShortTheChargingWindowAfterAHeatPause() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs, policy: WritePolicy(adapterControl: true))
        warm(mac, model)
        mac.run(10, model: model)
        #expect(mac.chargerOff && model.requested.mode == .heatPaused)
        mac.run(300, model: model)
        #expect(!mac.chargerOff, "the pause's 5 minutes are up: the charging window")
        mac.helperDown = true
        mac.run(10, model: model)
        #expect(model.helper != .connected)
        mac.helperDown = false
        let back = mac.now
        var offAgain: Date?
        mac.run(200, model: model) { if offAgain == nil, mac.chargerOff { offAgain = mac.now } }
        #expect(offAgain == nil, "the charger went off again \(Int(offAgain?.timeIntervalSince(back) ?? 0)) s after the helper answered")
    }

    /// Quitting and reopening Plateau inside the charging window after a heat pause. As in the app, the
    /// helper's first reply arrives after the first reading; the window still runs its 5 minutes.
    @Test func aRelaunchKeepsTheChargingWindowAfterAHeatPause() {
        let storage = AppModel.Storage(defaults: MemoryStateStore(), historyDirectory: testTempFolder
            .appendingPathComponent("plateau-heat-\(UUID().uuidString)", isDirectory: true))
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true), macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let first = AppModel(launchMode: .normal, persist: true, hooks: hooks, storage: storage)
        first.start()
        warm(mac, first)
        mac.run(310, model: first)
        #expect(!mac.chargerOff && first.requested.mode != .heatPaused, "in the charging window")
        first.shutdown()
        mac.now += 10
        mac.replyDelay = 1
        let second = AppModel(launchMode: .normal, persist: true, hooks: hooks, storage: storage)
        second.start()
        #expect(second.helper != .connected, "the first reading came before the helper's first reply")
        mac.replyDelay = 0
        let reopened = mac.now
        var offAgain: Date?
        mac.run(200, model: second) { if offAgain == nil, mac.chargerOff { offAgain = mac.now } }
        #expect(second.helper == .connected)
        #expect(offAgain == nil, "the charger went off again \(Int(offAgain?.timeIntervalSince(reopened) ?? 0)) s after reopening")
    }

    @Test func aLimitUnder80GoesToMacOSAndUnder50IsRaisedTo50() {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        let (mac, model) = start(prefs)
        model.setLimit(60)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 60))
        mac.run(10, model: model)
        #expect(model.limitInForce == 60 && model.settings.chargeLimit == 60)
        var final: String?
        #expect(model.perform(.setChargeLimit(55)) { final = $0 } == AppModel.sentToHelperOutcome)
        #expect(final == "Done" && prefs.values.limit == 55)
        #expect(model.perform(.setChargeLimit(30)) { final = $0 } == AppModel.sentToHelperOutcome)
        #expect(final == "Set macOS's Charge Limit to 50% (the lowest Plateau sets)" && prefs.values.limit == 50)
        withExtendedLifetime(mac) {}
    }

    /// plateau://limit/83 reaches macOS's limit: it takes the nearest of macOS's own steps, as the gauge,
    /// stepper and System Settings offer. 83 has never been written on this Mac.
    @Test func aLimitBetweenMacOSsStepsIsRoundedToTheNearest() {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        let (mac, model) = start(prefs)
        model.setLimit(83)
        #expect(prefs.values.limit == 85)
        withExtendedLifetime(mac) {}
    }

    /// The link's question names the limit that will really be set.
    @Test func aLinkBetweenStepsSaysWhichLimitItSets() {
        #expect(AppModel.linkDescription(["limit", "83"], limitRange: 80...100, step: 5, byMacOS: true)
                == "Set the charge limit to 85% (asked for 83%; macOS's Charge Limit goes in steps of 5%)")
        #expect(AppModel.linkDescription(["limit", "85"], limitRange: 80...100, step: 5, byMacOS: true)
                == "Set the charge limit to 85%")
        #expect(AppModel.linkDescription(["limit", "60"], limitRange: LimitInput.macOSRange, step: 5, byMacOS: true)
                == "Set the charge limit to 60%")
        #expect(AppModel.linkDescription(["limit", "30"], limitRange: LimitInput.macOSRange, step: 5, byMacOS: true)
                == "Set the charge limit to 50% (asked for 30%; macOS's Charge Limit goes from 50% to 100%)")
    }

    @Test func aLimitMacOSNeverShowsIsReportedAndNotKeptOnScreen() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        prefs.powerAgentFollows = false
        let (mac, model) = start(prefs)
        model.setLimit(85)
        #expect(model.limitInForce == 85)
        mac.run(40, model: model)
        #expect(model.pendingMacOSLimit == nil)
        #expect(model.limitInForce == 80, "back to what macOS actually reports")
        #expect(model.lastActionMessage == "macOS hasn't shown the 85% limit yet; it reports 80%.")
    }

    @Test func puttingBackAfterAChangeElsewhereSaysSoAndChangesNothing() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.setLimit(90)
        prefs.values = MCLValues(featureState: 1, limit: 100)
        model.restoreMacOSLimit()
        #expect(prefs.values.limit == 100)
        #expect(model.lastActionMessage == "Left as is: changed since Plateau set it")
        #expect(!model.macOSLimitChangedByPlateau)
        withExtendedLifetime(mac) {}
    }

    @Test func withNoMacOSLimitTheSliderStartsAt100AndSchedulesGoToMacOS() {
        let prefs = FakeMacOSLimit(state: nil, limit: nil)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.settings.chargeLimit = 60
        model.start()
        #expect(model.systemLimit?.reading == SystemChargeLimit.Reading.none)
        #expect(model.limitInForce == 100, "no macOS limit: it charges to 100%, not Plateau's unusable 60%")
        model.setLimit(85)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 85))
        var final: String?
        #expect(model.perform(.setChargeLimit(90)) { final = $0 } == AppModel.sentToHelperOutcome)
        #expect(final == "Done")
        #expect(prefs.values.limit == 90)
        withExtendedLifetime(mac) {}
    }

    /// Setting macOS's limit can't pause charging below it, so once the battery drops under the limit no
    /// pause is asked for.
    @Test func noPauseIsAskedForBelowMacOSsLimit() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        #expect(model.feature(.chargeLimit)?.state == .works)
        mac.level.percent = 80
        model.tick()
        mac.level.percent = 77
        model.tick()
        #expect(model.requested.allowCharging, "no pause asked for below macOS's limit")
        #expect(model.isEnforced)
        #expect(!model.notices.contains { $0.contains("below macOS's 80% Charge Limit") })
    }

    // macOS takes a new limit mid-charge only at the battery's next percent (this Mac, 2026-12-18).

    @Test func aLimitSentWhileChargingWaitsForTheNextPercentWithoutAnError() {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        prefs.powerAgentFollows = false
        let (mac, model) = start(prefs)
        mac.charging = true
        model.tick()
        model.setLimit(80)
        #expect(prefs.values.limit == 80 && model.limitInForce == 80)
        mac.run(40, model: model)
        #expect(model.pendingMacOSLimit == nil)
        #expect(model.macOSLimitAwaitingNextPercent?.value == 80)
        #expect(model.lastActionMessage == nil, "waiting for the next percent isn't a failure")
        #expect(model.limitInForce == 90, "what macOS really holds until it switches")
        #expect(model.notices.contains { $0.hasPrefix("macOS switches to the 80% Charge Limit when the battery's percentage next changes") })
        mac.level.percent = 81
        prefs.reported = 80
        mac.run(20, model: model)
        #expect(model.macOSLimitAwaitingNextPercent == nil && model.limitInForce == 80)
        #expect(model.lastActionMessage == nil)
        #expect(!model.notices.contains { $0.contains("percentage next changes") })
        #expect(prefs.writes.count == 1, "nothing re-sent")
    }

    @Test func aLimitStillNotTakenAfterTheNextPercentIsReported() {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        prefs.powerAgentFollows = false
        let (mac, model) = start(prefs)
        mac.charging = true
        model.tick()
        model.setLimit(80)
        mac.run(60, model: model)
        #expect(model.macOSLimitAwaitingNextPercent != nil)
        mac.level.percent = 81
        mac.run(60, model: model)
        #expect(model.macOSLimitAwaitingNextPercent != nil, "still inside the grace")
        mac.run(90, model: model)                     // reads every 15 s: the grace ends by +120 s
        #expect(model.macOSLimitAwaitingNextPercent == nil)
        #expect(model.lastActionMessage == "macOS hasn't taken the 80% Charge Limit; it still reports 90%. Set it in System Settings → Battery → Charging.")
        #expect(prefs.writes.count == 1)
    }

    @Test func aNewLimitReplacesOneStillWaiting() {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        prefs.powerAgentFollows = false
        let (mac, model) = start(prefs)
        mac.charging = true
        model.tick()
        model.setLimit(80)
        mac.run(40, model: model)
        #expect(model.macOSLimitAwaitingNextPercent?.value == 80)
        prefs.powerAgentFollows = true
        model.setLimit(85)                            // macOS takes this one at once
        #expect(model.macOSLimitAwaitingNextPercent == nil, "the 80% it was waiting for is no longer wanted")
        mac.level.percent = 81
        mac.run(300, model: model)
        #expect(model.lastActionMessage == nil, "no stale complaint about 80%")
        #expect(model.limitInForce == 85)
    }

    @Test func aLimitWaitingForAPercentThatNeverChangesGivesUpAtTheCap() {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        prefs.powerAgentFollows = false
        let (mac, model) = start(prefs)
        mac.charging = true
        model.tick()
        model.setLimit(80)
        mac.run(MacOSLimitTracker.awaitingCap - 100, model: model)
        #expect(model.macOSLimitAwaitingNextPercent != nil, "a weak charger can take most of an hour for a percent")
        mac.run(200, model: model)
        #expect(model.macOSLimitAwaitingNextPercent == nil)
        #expect(model.lastActionMessage?.hasPrefix("macOS hasn't taken the 80% Charge Limit") == true)
    }

    @Test func aFailedChangeLeavesPlateausSavedLimitAsItWas() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        let saved = model.settings.chargeLimit
        mac.helperDown = true
        model.setLimit(95)
        #expect(model.settings.chargeLimit == saved)
        #expect(model.pendingMacOSLimit == nil)
        #expect(model.lastActionMessage?.hasPrefix("macOS's Charge Limit wasn't changed") == true)
        #expect(prefs.writes.isEmpty)
    }

    @Test func aScheduledCalibrationIsReportedAsSkippedNotDone() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs, policy: WritePolicy(adapterControl: true))     // setting the limit not allowed
        let outcome = model.perform(.startCalibration)
        #expect(outcome.hasPrefix("Skipped:") && outcome.contains("80% Charge Limit would stop the charge to 100%"))
        #expect(model.controller.calibration == nil)
        withExtendedLifetime(mac) {}
    }

    @Test func puttingBackTheOriginal() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.setLimit(95)
        mac.run(5, model: model)
        #expect(model.limitInForce == 95)
        model.restoreMacOSLimit()
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80))
        #expect(!model.macOSLimitChangedByPlateau)
        mac.run(5, model: model)
        #expect(model.limitInForce == 80)
    }

    @Test func withThePolicyOffOrInTheSimulatorNothingIsSent() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac1, model) = start(prefs, policy: WritePolicy(adapterControl: true))
        #expect(!model.canSetMacOSLimit && model.feature(.chargeLimit)?.state == .byMacOS)
        model.setLimit(90)
        #expect(prefs.writes.isEmpty)
        let (mac2, sim) = start(prefs)
        sim.simulation = true
        #expect(!sim.canSetMacOSLimit)
        sim.setLimit(90)
        #expect(prefs.writes.isEmpty)
        withExtendedLifetime((mac1, mac2)) {}
    }
}


@Suite("macOS's Charge Limit: lifted for Top up and calibration")
@MainActor
struct MacOSLimitLiftTests {
    func start(_ prefs: FakeMacOSLimit) -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let model = mac.launch(limit: prefs)
        return (mac, model)
    }

    @Test func topUpLiftsTo100AndUnpluggingPutsTheLimitBack() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        #expect(model.feature(.topUp)?.state == .works)
        let saved = model.settings.chargeLimit
        model.toggleTopUp()
        #expect(prefs.values.limit == 100)
        #expect(model.controller.macOSLimitLiftedFrom == 80)
        #expect(model.limitInForce == 80, "the limit is still yours; it's only lifted")
        #expect(model.settings.chargeLimit == saved, "Plateau's own saved limit isn't touched")
        mac.run(10, model: model)
        mac.cablePluggedIn = false
        mac.run(10, model: model)
        #expect(!model.controller.topUpActive)
        #expect(prefs.values.limit == 80 && model.controller.macOSLimitLiftedFrom == nil)
    }

    @Test func topUpPutsALimitUnder80Back() {
        let prefs = FakeMacOSLimit(state: 1, limit: 60)
        let (mac, model) = start(prefs)
        #expect(model.limitInForce == 60)
        model.startTopUp()
        mac.run(10, model: model)
        #expect(prefs.values.limit == 100)
        model.stopTopUp()
        mac.run(10, model: model)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 60))
        #expect(model.controller.macOSLimitLiftedFrom == nil)
    }

    @Test func aPutBackWhileChargingWaitsForTheNextPercentAndIsntRetried() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        #expect(prefs.reported == 100)
        mac.charging = true
        mac.level.percent = 85
        mac.run(10, model: model)
        prefs.powerAgentFollows = false               // mid-charge: macOS waits for the next percent
        model.toggleTopUp()
        mac.run(10, model: model)
        #expect(prefs.values.limit == 80 && model.controller.macOSLimitLiftedFrom == nil)
        mac.run(40, model: model)
        #expect(model.macOSLimitAwaitingNextPercent?.value == 80)
        #expect(model.lastActionMessage == nil)
        let writes = prefs.writes.count
        mac.run(120, model: model)
        #expect(prefs.writes.count == writes, "no retry while macOS waits")
        mac.level.percent = 86
        prefs.reported = 80
        mac.run(20, model: model)
        #expect(model.macOSLimitAwaitingNextPercent == nil && model.lastActionMessage == nil)
    }

    @Test func aLiftMacOSHasntTakenYetIsStillPutBack() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        mac.charging = true
        mac.level.percent = 75
        model.tick()
        prefs.powerAgentFollows = false               // the lift to 100% waits for the next percent
        model.toggleTopUp()
        #expect(prefs.values.limit == 100)
        mac.run(40, model: model)
        #expect(model.macOSLimitAwaitingNextPercent?.value == 100)
        model.toggleTopUp()
        mac.run(10, model: model)
        #expect(prefs.values.limit == 80, "the preferences go back even though macOS never showed 100%")
        #expect(model.controller.macOSLimitLiftedFrom == nil)
        #expect(model.lastActionMessage == nil || !(model.lastActionMessage ?? "").contains("was changed to"))
    }

    @Test func endingTopUpByHandPutsItBackToo() {
        let prefs = FakeMacOSLimit(state: 1, limit: 85)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        mac.run(10, model: model)
        model.toggleTopUp()
        #expect(prefs.values.limit == 85)
        #expect(prefs.writes.map(\.limit) == [100, 85])
    }

    @Test func aLimitChosenDuringTopUpIsTheOneThatComesBack() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        mac.run(10, model: model)
        model.setLimit(90)
        #expect(prefs.values.limit == 100, "still lifted")
        #expect(model.limitInForce == 90)
        model.toggleTopUp()
        #expect(prefs.values.limit == 90)
    }

    @Test func aRelaunchAfterTopUpEndedStillPutsTheLimitBack() {
        let prefs = FakeMacOSLimit(state: 1, limit: 100)       // left lifted by a Plateau that quit
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.controller.macOSLimitLiftedFrom = 80             // as loaded from the saved state
        model.start()
        #expect(prefs.values.limit == 80)
        #expect(model.controller.macOSLimitLiftedFrom == nil)
    }

    @Test func ifTheLiftFailsTopUpStopsAndSaysWhy() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        mac.helperDown = true
        model.toggleTopUp()
        #expect(!model.controller.topUpActive)
        #expect(model.controller.macOSLimitLiftedFrom == nil)
        #expect(model.lastActionMessage == "Top up stopped: macOS's Charge Limit couldn't be lifted to 100%.")
        #expect(prefs.writes.isEmpty)
    }

    @Test func aFailedPutBackIsRetriedLaterNotInALoop() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        mac.run(10, model: model)
        mac.helperDown = true
        let before = mac.sent.count
        model.toggleTopUp()                                   // ends Top up; the put-back fails
        #expect(model.controller.macOSLimitLiftedFrom == 80, "kept, to try again")
        #expect(mac.sent.count - before < 10, "no retry loop")
        mac.run(20, model: model)
        #expect(prefs.values.limit == 100, "still waiting out the retry delay")
        mac.helperDown = false
        mac.run(20, model: model)
        #expect(prefs.values.limit == 80)
        #expect(model.controller.macOSLimitLiftedFrom == nil)
    }

    @Test func calibrationRunsWithTheLimitLiftedAndPutsItBackWhenStopped() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        #expect(model.calibrationBlocker == nil, "allowed once Plateau can lift macOS's limit")
        model.startCalibration()
        #expect(model.controller.calibration != nil)
        #expect(prefs.values.limit == 100)
        mac.run(10, model: model)
        model.stopCalibration()
        #expect(prefs.values.limit == 80)
    }

    /// Quitting during Top up puts macOS's limit back at once, not only at the next launch.
    @Test func quittingDuringTopUpPutsTheLimitBack() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        mac.run(10, model: model)
        #expect(prefs.values.limit == 100)
        model.shutdown()
        #expect(prefs.values.limit == 80)
        #expect(model.controller.macOSLimitLiftedFrom == nil)
    }

    /// Switching to the simulator during Top up ends it and puts macOS's limit back. If the helper couldn't
    /// then, the lift stays on record, and quitting from the simulator puts it back, as from anywhere.
    @Test func quittingFromTheSimulatorPutsARealLiftBack() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        mac.run(10, model: model)
        #expect(prefs.values.limit == 100)
        prefs.failWrites = true
        model.simulation = true
        mac.run(60, model: model)
        #expect(prefs.values.limit == 100 && model.controller.macOSLimitLiftedFrom == 80, "kept on record in the simulator")
        prefs.failWrites = false
        model.shutdown()
        #expect(prefs.values.limit == 80)
        #expect(model.controller.macOSLimitLiftedFrom == nil)
    }

    /// The put-back at a quit from the simulator gets no reply, and Plateau opens in the simulator again:
    /// the lift is still on record there, and is put back.
    @Test func aPutBackThatFailsAtAQuitFromTheSimulatorIsDoneAtTheNextOpening() {
        let storage = AppModel.Storage(defaults: MemoryStateStore(), historyDirectory: testTempFolder
            .appendingPathComponent("plateau-lift-\(UUID().uuidString)", isDirectory: true))
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let first = AppModel(launchMode: .normal, persist: true, hooks: hooks, storage: storage)
        first.start()
        first.toggleTopUp()
        mac.run(10, model: first)
        mac.helperDown = true
        first.simulation = true
        mac.run(10, model: first)
        first.shutdown()
        #expect(prefs.values.limit == 100, "no reply: nothing put back")
        mac.helperDown = false
        let second = AppModel(launchMode: .normal, persist: true, hooks: hooks, storage: storage)
        second.start()
        mac.run(60, model: second)
        #expect(second.simulation && second.controller.macOSLimitLiftedFrom == nil)
        #expect(prefs.values.limit == 80)
    }

    /// battlimit can list a second active entry below 100% (Optimized Charging, say) while the
    /// preferences still hold Plateau's 100%: the helper, which knows what it wrote, decides.
    @Test func aSecondEntryInBattlimitDoesntStopThePutBack() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = {
            prefs.values.limit == 100
                ? SystemChargeLimit(.limits([.init(soc: 100, reason: "manualChargeLimit", terminated: false, drain: true),
                                             .init(soc: 80, reason: "other", terminated: false, drain: true)]))
                : prefs.limitReading
        }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.toggleTopUp()
        mac.run(60, model: model)
        model.toggleTopUp()
        mac.run(60, model: model)
        #expect(prefs.values.limit == 80)
        #expect(model.controller.macOSLimitLiftedFrom == nil)
    }

    @Test func aLimitChangedElsewhereWhileLiftedIsLeftThere() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        mac.run(10, model: model)
        // The owner sets 90% in System Settings while Top up runs.
        prefs.values = MCLValues(featureState: 1, limit: 90)
        prefs.reported = 90
        model.toggleTopUp()
        #expect(prefs.values.limit == 90, "the newer choice wins")
        #expect(prefs.writes.map(\.limit) == [100], "nothing written after the lift")
        #expect(model.controller.macOSLimitLiftedFrom == nil)
        #expect(model.lastActionMessage?.contains("changed to 90%") == true)
    }

    @Test func aLimitSwitchedOffElsewhereWhileLiftedStaysOff() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        mac.run(10, model: model)
        prefs.values = MCLValues(featureState: 0, limit: 100)
        prefs.reported = nil
        model.toggleTopUp()
        mac.run(120, model: model)
        #expect(prefs.writes.map(\.limit) == [100])
        #expect(model.limitInForce == 100, "off: macOS charges to 100%")
        // On again, and still at Plateau's 100%: the person's 80% goes back.
        prefs.values = MCLValues(featureState: 1, limit: 100)
        prefs.reported = 100
        mac.run(60, model: model)
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80) && model.controller.macOSLimitLiftedFrom == nil)
    }

    @Test func thePutBackDecidesOnAFreshReadingNotAMinuteOldOne() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        mac.run(10, model: model)
        prefs.reported = 95                     // changed elsewhere; the app's last reading still says 100
        prefs.values = MCLValues(featureState: 1, limit: 95)
        mac.run(5, model: model)                // well inside the once-a-minute read
        #expect(model.macOSLimit == 100, "the app hasn't re-read yet")
        model.toggleTopUp()
        #expect(prefs.values.limit == 95)
        #expect(prefs.writes.map(\.limit) == [100])
    }

    @Test func aPutBackThatCantBeSentShowsMacOSsRealLimitAndSaysSo() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        mac.run(10, model: model)
        mac.helperDown = true
        model.toggleTopUp()
        // The charger request doesn't change (there's no pause to send any more), so it's the next status
        // poll, at most 30 s on, that finds the helper gone.
        mac.run(35, model: model)
        #expect(model.helper != .connected)
        #expect(model.macOSLimitPutBackWaiting == 80)
        #expect(model.limitInForce == 100, "what macOS really holds, not the 80% waiting to go back")
        #expect(model.notices.contains { $0.contains("Plateau will put 80% back once the helper is connected again") }, "\(model.notices)")
        mac.helperDown = false
        mac.run(60, model: model)
        #expect(prefs.values.limit == 80 && model.macOSLimitPutBackWaiting == nil)
        #expect(!model.notices.contains { $0.contains("still lifted") })
    }

    @Test func noLimitToLiftMeansNothingIsWritten() {
        let prefs = FakeMacOSLimit(state: 1, limit: 100)
        let (mac, model) = start(prefs)
        model.toggleTopUp()
        #expect(model.controller.topUpActive && prefs.writes.isEmpty)
        #expect(model.controller.macOSLimitLiftedFrom == nil)
        withExtendedLifetime(mac) {}
    }
}

/// On this Mac `pmset -g battlimit` can say "No battery level limits set" on battery although the limit
/// is still set (2026-12-19: silent from 00:40 to 20:20 after a night unplugged and asleep; unplugged
/// while awake at 20:58 it kept reporting 80%). The fake Mac is silent whenever it's on battery.
@Suite("macOS's Charge Limit: silent on battery")
@MainActor
struct MacOSLimitOnBatteryTests {
    func start(_ prefs: FakeMacOSLimit, policy: WritePolicy = WritePolicy(adapterControl: true, macOSChargeLimit: true),
               onCharger: Bool = true) -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: policy, macOSLimit: prefs)
        mac.cablePluggedIn = onCharger
        let model = mac.launch(limit: prefs)
        return (mac, model)
    }

    @Test func theLimitReadOnTheChargerStandsOnBattery() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs, policy: WritePolicy())          // monitoring only, as installed today
        mac.run(10, model: model)
        #expect(model.macOSLimit == 80 && model.limitHeldByMacOS)
        mac.cablePluggedIn = false
        mac.run(600, model: model)
        #expect(model.systemLimit?.reading != SystemChargeLimit.Reading.none, "silence on battery isn't 'no limit'")
        #expect(model.macOSLimit == 80 && model.limitHeldByMacOS && model.limitInForce == 80)
        #expect(model.macOSLimitFromEarlierReport)
        #expect(model.notices.contains { $0.contains("goes by the last limit it reported: 80%") })
        #expect(model.lastActionMessage == nil)
        mac.cablePluggedIn = true
        mac.run(70, model: model)
        #expect(model.macOSLimit == 80 && !model.macOSLimitFromEarlierReport)
    }

    @Test func nothingToPauseOnBattery() {
        let mac = FakeMac(policy: WritePolicy())      // no macOS limit: Plateau's own 80% applies
        mac.level.percent = 85
        let model = mac.launch()
        model.settings.chargeLimit = 80
        mac.run(10, model: model)
        #expect(model.notices.contains { $0.contains("Nothing pauses charging at 80%") }, "on the charger it's worth saying")
        mac.cablePluggedIn = false
        mac.run(10, model: model)
        #expect(!model.notices.contains { $0.contains("Nothing pauses charging") }, "on battery nothing charges")
    }

    @Test func startedOnBatteryItSaysWhyTheLimitIsntKnownYet() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs, policy: WritePolicy(), onCharger: false)
        mac.run(10, model: model)
        #expect(model.macOSLimit == nil)
        #expect(model.systemLimit?.reading != SystemChargeLimit.Reading.none)
        #expect(model.notices.contains { $0.contains("isn't reporting its Charge Limit on battery") })
        mac.cablePluggedIn = true
        mac.run(70, model: model)
        #expect(model.macOSLimit == 80)
        #expect(!model.notices.contains { $0.contains("isn't reporting its Charge Limit on battery") })
    }

    @Test func aLimitSetOnBatteryWaitsForTheChargerInsteadOfFailing() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        mac.run(10, model: model)
        mac.cablePluggedIn = false
        mac.run(10, model: model)
        model.setLimit(90)
        #expect(prefs.values.limit == 90)
        mac.run(3600, model: model)
        #expect(model.lastActionMessage == nil, "no failure while macOS can't show it")
        #expect(model.macOSLimitAwaitingNextPercent?.value == 90)
        #expect(model.notices.contains { $0.contains("check for the 90% once the charger is connected") })
        #expect(model.notices.filter { $0.contains("isn't reporting its Charge Limit") }.count == 1, "one notice, not two")
        mac.cablePluggedIn = true
        mac.run(70, model: model)
        #expect(model.macOSLimitAwaitingNextPercent == nil && model.macOSLimit == 90)
        #expect(model.lastActionMessage == nil)
    }

    @Test func aLimitSetOnBatteryThatMacOSNeverTakesIsReportedOnceOnTheCharger() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        mac.run(10, model: model)
        mac.cablePluggedIn = false
        mac.run(10, model: model)
        prefs.powerAgentFollows = false
        model.setLimit(90)
        mac.run(3600, model: model)
        #expect(model.lastActionMessage == nil)
        mac.cablePluggedIn = true
        mac.run(60, model: model)
        #expect(model.lastActionMessage == nil, "macOS gets its grace once the charger is back")
        mac.run(120, model: model)
        #expect(model.lastActionMessage?.hasPrefix("macOS hasn't taken the 90% Charge Limit; it still reports 80%") == true)
    }

    @Test func unpluggingDuringTheGraceGivesMacOSAFreshGraceOnTheCharger() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        mac.charging = true
        mac.level.percent = 70
        mac.run(10, model: model)
        prefs.powerAgentFollows = false
        model.setLimit(90)
        mac.run(40, model: model)
        #expect(model.macOSLimitAwaitingNextPercent?.value == 90)
        mac.level.percent = 71                        // the grace starts here
        mac.run(60, model: model)
        mac.cablePluggedIn = false
        mac.run(600, model: model)
        mac.cablePluggedIn = true
        mac.charging = false                          // back on the charger and not charging: grace starts
        mac.run(60, model: model)
        #expect(model.lastActionMessage == nil, "the grace counts again from the charger, not from 71%")
        mac.run(120, model: model)
        #expect(model.lastActionMessage?.hasPrefix("macOS hasn't taken the 90% Charge Limit") == true)
    }

    @Test func whenMacOSKeepsReportingOnBatteryALimitSetThereShowsAtOnce() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        prefs.onCharger = nil                         // as on 2026-12-19 at 20:58: still reporting
        mac.run(10, model: model)
        mac.cablePluggedIn = false
        mac.run(70, model: model)
        #expect(model.macOSLimit == 80 && !model.macOSLimitFromEarlierReport)
        model.setLimit(90)
        mac.run(10, model: model)
        #expect(model.macOSLimit == 90 && model.pendingMacOSLimit == nil)
        #expect(model.macOSLimitAwaitingNextPercent == nil && model.lastActionMessage == nil)
    }

    @Test func topUpEndedByUnpluggingStillPutsTheLimitBackOnBattery() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        mac.run(10, model: model)
        model.toggleTopUp()
        mac.run(10, model: model)
        #expect(prefs.values.limit == 100)
        mac.cablePluggedIn = false
        mac.run(3600, model: model)
        #expect(!model.controller.topUpActive && model.controller.macOSLimitLiftedFrom == nil)
        #expect(prefs.values.limit == 80, "put back while on battery")
        #expect(model.lastActionMessage == nil)
        mac.cablePluggedIn = true
        mac.run(70, model: model)
        #expect(model.macOSLimit == 80 && model.macOSLimitAwaitingNextPercent == nil)
    }
}

/// A scheduled change of macOS's limit is logged with the helper's answer, not "Done" first.
@Suite("Schedule log: macOS's limit is logged with the helper's answer")
@MainActor
struct ScheduleMacOSLimitOutcomeTests {
    @Test func aRefusedChangeIsLoggedAsFailed() {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        let mac = FakeMac(policy: WritePolicy(macOSChargeLimit: true), macOSLimit: prefs)
        let model = mac.launch(limit: prefs)
        prefs.failWrites = true
        var final: String?
        #expect(model.perform(.setChargeLimit(85)) { final = $0 } == AppModel.sentToHelperOutcome)
        #expect(final?.hasPrefix("Failed") == true, "got \(final ?? "nothing")")
        #expect(prefs.values.limit == 90)
    }
}
