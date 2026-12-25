import Foundation
import Testing

private func dir() -> String {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-limitcheck-\(UUID().uuidString)").path
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}
private func on(_ n: Int) -> MCLValues { MCLValues(featureState: 1, limit: n) }

/// While the limit check runs (minutes), Plateau's own limit control is held back, so a person who sees
/// the raised limit changes it in System Settings. That newer choice wins, as it does everywhere else.
@Suite("A limit chosen elsewhere while the limit check runs")
struct LimitChosenDuringCheckTests {
    /// Runs the check; the person makes `choice` once the check has written `afterWrites` times (1: raised, 2: put back).
    func run(_ prefs: FakeMacOSLimit, _ d: String, choice: MCLValues, afterWrites: Int, defers: Bool = false, stopped: Bool = false) -> (MacOSLimitVerification.Report, SMCController) {
        let smc = FakeSMC.thisMac()
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: .disabled, policyNote: "test",
                                store: HelperStateStore(path: d + "/helper-state.json", requireRootOwner: false),
                                batteryPercent: { 80 }, macOSLimit: prefs)
        let bat = defers ? FakeLimitBattery.likeThisMac(prefs) : FakeLimitBattery(prefs)
        bat.percent = prefs.values.limit ?? 80
        var chosen = false
        let stop = StopRequest()
        let env = MacOSLimitVerification.Environment(
            controller: ctl, readLimit: { prefs.limitReading },
            wait: { s in
                bat.clock += s
                if !chosen, prefs.writes.count >= afterWrites { chosen = true; prefs.values = choice; prefs.notifyChanged(); if stopped { stop.request(CheckRecord.stoppedByYou) } }
            },
            stop: stop, log: { _ in }, readBattery: { bat.reading() }, now: { bat.clock })
        return (MacOSLimitVerification(env: env).run(), ctl)
    }

    @Test(arguments: [on(85), on(75), MCLValues(featureState: 2, limit: 90)])
    func itIsKeptWhenTheCheckEnds(choice: MCLValues) {
        let prefs = FakeMacOSLimit(state: 1, limit: 80), d = dir()
        let (r, ctl) = run(prefs, d, choice: choice, afterWrites: 1)
        #expect(prefs.values == choice, "the newer choice stays")
        #expect(SetupCheckOutcome(r) == .stopped(MacOSLimitVerification.changedElsewhereNote), "not a failure: the feature isn't switched off")
        #expect(!ctl.hasOutstandingChanges && ctl.checkRestore == nil, "nothing left to put back later")
    }

    /// Nothing there isn't a choice: the original is put back.
    @Test func emptyPreferencesAreNoChoice() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80), d = dir()
        _ = run(prefs, d, choice: MCLValues(featureState: nil, limit: nil), afterWrites: 1)
        #expect(prefs.values == on(80))
    }

    /// The person's Stop stays theirs: a check cut short any other way starts again by itself.
    @Test func aStopKeepsItsReason() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (r, _) = run(prefs, dir(), choice: on(85), afterWrites: 1, stopped: true)
        #expect(prefs.values == on(85) && SetupCheckOutcome(r) == .stopped(CheckRecord.stoppedByYou))
    }

    @Test func itIsKeptOverALimitPlateauHeld() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 85), d = dir()
        try JSONEncoder().encode(HelperState(dirty: ["macoslimit"], macOSLimitOriginal: on(80), macOSLimitWritten: on(85)))
            .write(to: URL(fileURLWithPath: d + "/helper-state.json"))
        let (_, ctl) = run(prefs, d, choice: on(70), afterWrites: 1)
        #expect(prefs.values == on(70))
        #expect(!ctl.hasOutstandingChanges, "the person's limit now, not Plateau's to undo")
    }

    /// The put-back is through, and the check waits for macOS to take it (up to 10 minutes).
    @Test func aChoiceMadeWhileMacOSTakesThePutBackIsNoFailure() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80), d = dir()
        let (r, _) = run(prefs, d, choice: on(85), afterWrites: 2, defers: true)
        #expect(prefs.values == on(85))
        #expect(SetupCheckOutcome(r) == .stopped(MacOSLimitVerification.changedElsewhereNote))
    }
}

@Suite("Helper states the app must name correctly")
struct HelperStateTests {
    /// Only the launchd file left: Start fails and Remove refuses, so the section must offer Install.
    @Test func withoutItsProgramTheHelperIsNotInstalled() {
        func installed(_ files: Set<String>) -> Bool { AppModel.helperFilesInstalled { files.contains($0) } }
        #expect(installed([HelperIPC.launchDaemonPlist, HelperIPC.installedBinary]))
        #expect(!installed([HelperIPC.launchDaemonPlist]))
    }

    /// The kernel refuses a standard account on the root:admin 0660 socket: here, a socket nobody may write to.
    @Test func aStandardAccountIsToldWhyNotThatTheHelperStopped() throws {
        let path = NSTemporaryDirectory() + "plateau-refused-\(getpid()).sock"
        let server = HelperSocketServer(path: path, mode: 0, authorize: { _ in true }, handle: { _, _ in HelperResponse(ok: true) })
        try server.bind()
        defer { unlink(path) }
        var link = HelperLink()
        do { _ = try HelperClient.send(HelperRequest(command: .status), socketPath: path); Issue.record("connected") }
        catch { link.absorbFailure("\(error)", notInstalled: false) }
        #expect(HelperSetupState.from(unused: false, connection: link.connection, helperBuild: nil, ours: "x", filesInstalled: true) == .notAdmin)
    }
}

@Suite("The helper's hourly limit and follow-up with the clock set back")
struct ClockSetBackTests {
    @Test func aCheckIsntHeldBackUntilTheClockCatchesUp() {
        let rig = SetupRig(consent: [.powerMode])
        rig.passing(.powerMode)
        #expect(rig.runner.run(.powerMode) == nil)
        rig.now -= 7 * 86_400
        rig.now += 2 * 3600
        #expect(rig.runner.run(.powerMode) == nil)
    }

    /// "Putting your limit back" is followed once a minute, by the record's wall clock.
    @Test func aRestoreIsStillFollowed() throws {
        let rig = SetupRig(consent: [.macOSChargeLimit])
        try rig.store.save(CheckRecord(feature: .macOSChargeLimit, result: .restoring, stamp: rig.identity.stamp, checkVersion: 1,
                                       helperSource: "test", finishedAt: rig.now))
        let svc = rig.service(prefs: FakeMacOSLimit(state: 1, limit: 80))
        rig.limitReports = [80]
        rig.now -= 7 * 86_400
        svc.watchdogTick(now: Date(timeIntervalSince1970: 1_800_000_015))
        #expect(rig.runner.record(.macOSChargeLimit)?.result == .failed, "followed, and over")
    }
}
