import Foundation
import Testing

private let setupT0 = Date(timeIntervalSince1970: 1_800_000_000)
private let setupIdentity = MachineIdentity(model: "Mac16,7", osBuild: "26C62")

/// A temp setup folder, a runner with fake checks, and (on request) a helper service around them.
final class SetupRig {
    let folder: String
    let store: SetupStore
    /// Whose stamp the runner writes and the policy is loaded against (an app on the rig needs this Mac's).
    let identity: MachineIdentity
    var now = setupT0
    /// When true, a started check waits in `pending` until the test runs it.
    var deferStart = false
    var pending: [() -> Void] = []
    var checks: [SetupFeature: SetupCheck] = [:]
    lazy var runner = SetupCheckRunner(
        store: store, checks: checks, stamp: identity.stamp, helperSource: "test",
        clock: { [unowned self] in now },
        start: { [unowned self] work in if deferStart { pending.append(work) } else { work() } })

    init(consent: [SetupFeature]?, identity: MachineIdentity? = nil) {
        self.identity = identity ?? setupIdentity
        folder = testTempFolder.appendingPathComponent("plateau-setup-run-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        store = SetupStore(folder: folder, requireRoot: false)
        if let consent {
            try? JSONEncoder().encode(SetupConsent(features: consent)).write(to: URL(fileURLWithPath: store.consentPath))
        }
    }

    /// As after an earlier pass: the policy switch on, with the version of the check that passed, and
    /// the passing record. `checkVersion` 1 writes no version, as files from before the key have none.
    func passedEarlier(_ f: SetupFeature, checkVersion: Int? = nil) throws {
        try store.enable(f, evidence: "checked", stamp: identity.stamp)
        let version = checkVersion ?? f.checkVersion
        if version != f.checkVersion, var p = policyOnDisk {
            p.checkVersions[f.rawValue] = version == 1 ? nil : version
            try JSONEncoder().encode(p).write(to: URL(fileURLWithPath: store.policyPath))
        }
        try store.save(CheckRecord(feature: f, result: .passed, stamp: identity.stamp, checkVersion: version,
                                   helperSource: "test", finishedAt: now))
    }

    func passing(_ f: SetupFeature, evidence: String = "checked") { checks[f] = { _, log in log("ran"); return .passed(evidence: evidence) } }

    var policyOnDisk: WritePolicy? {
        (try? Data(contentsOf: URL(fileURLWithPath: store.policyPath))).flatMap { try? JSONDecoder().decode(WritePolicy.self, from: $0) }
    }

    let smc = FakeSMC.thisMac()
    var controller: SMCController?
    var serviceLog: [String] = []
    var events: [String] = []
    /// What `pmset -g battlimit` reports to the service's restore follow-up.
    var limitReports: [Int?] = []
    var limitReads = 0

    func service(prefs: FakeMacOSLimit? = nil, readLimit: (() -> SystemChargeLimit)? = nil, readBattery: @escaping () -> BatterySnapshot? = { nil },
                 inputPower: @escaping () -> Double? = { nil }) -> HelperService {
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: .disabled, policyNote: "test",
                                store: HelperStateStore(path: folder + "/helper-state.json", requireRootOwner: false),
                                batteryPercent: { 80 }, macOSLimit: prefs)
        let path = store.policyPath, identity = identity
        ctl.policyLoader = {
            WritePolicy.load(data: try? Data(contentsOf: URL(fileURLWithPath: path)), ownerUID: 0, mode: 0o644, identity: identity)
        }
        controller = ctl
        // A pause while waiting for a check lets the (deferred) check run, as its thread would.
        return HelperService(controller: ctl, now: setupT0, log: { [unowned self] in serviceLog.append($0) },
                             pause: { [unowned self] _ in if !pending.isEmpty { pending.removeFirst()() } },
                             setup: runner,
                             readLimit: readLimit ?? { [unowned self] in
                                 limitReads += 1
                                 let l = limitReports.isEmpty ? nil : limitReports.removeFirst()
                                 return SystemChargeLimit(l.map { .limits([.init(soc: $0, reason: "manualChargeLimit", terminated: false, drain: true)]) } ?? .none)
                             }, readBattery: readBattery, inputPower: inputPower)
    }

    /// A charger check that has switched the charger off (recorded, CHIE off) and, once stopped,
    /// restores through the controller as the real one does.
    func midwayChargerCheck() {
        checks[.adapterControl] = { [unowned self] stop, _ in
            events.append("check saw stop: \(stop.reason ?? "none")")
            _ = controller?.rollBack(why: "check restore")
            events.append("check restored")
            return .stopped(stop.reason ?? "not stopped")
        }
        deferStart = true
    }

    /// Puts the Mac in the state the midway check holds: charger off, on record.
    func chargerHeldOff() throws {
        try controller?.recordForVerification(.adapter)
        smc.keys["CHIE"] = (smc.keys["CHIE"]!.type, [0x08])
    }
}

@Suite("Setup checks in the helper")
struct SetupCheckRunnerTests {
    @Test func refusedWithoutConsent() {
        let rig = SetupRig(consent: nil)
        var ran = false
        rig.checks[.adapterControl] = { _, _ in ran = true; return .passed(evidence: "x") }
        let why = rig.runner.run(.adapterControl)
        #expect(why?.contains("agreed") == true)
        #expect(!ran && rig.store.record(.adapterControl) == nil)
    }

    @Test func refusedForAFeatureNotConsented() {
        let rig = SetupRig(consent: [.powerMetrics])
        var ran = false
        rig.checks[.adapterControl] = { _, _ in ran = true; return .passed(evidence: "x") }
        #expect(rig.runner.run(.adapterControl) != nil)
        #expect(!ran)
    }

    @Test func oneAtATime() {
        let rig = SetupRig(consent: [.powerMetrics, .adapterControl])
        rig.passing(.adapterControl)
        rig.passing(.powerMetrics)
        rig.deferStart = true
        #expect(rig.runner.run(.adapterControl) == nil)
        #expect(rig.runner.running?.feature == .adapterControl)
        #expect(rig.runner.run(.powerMetrics) == SetupCheckRunner.checkRunning)
        rig.pending.removeFirst()()
        #expect(rig.runner.running == nil)
        #expect(rig.runner.run(.powerMetrics) == nil)
    }

    @Test func passSwitchesOnAndReloads() {
        let rig = SetupRig(consent: [.adapterControl])
        rig.passing(.adapterControl, evidence: "charger switched off and back on")
        let svc = rig.service()
        let r = svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0)
        #expect(r.ok, "\(r.error ?? "")")
        #expect(r.policy?.adapterControl == true)
        #expect(rig.policyOnDisk?.adapterControl == true)
        let record = rig.store.record(.adapterControl)
        #expect(record?.result == .passed && record?.stamp == setupIdentity.stamp && record?.lines == ["ran"])
        #expect(r.setup?.state(.adapterControl)?.record?.result == .passed)
    }

    /// A feature whose check fails is off, whatever passed before (an older pass, a
    /// hand-written policy, a re-check after a macOS or check update): its row says "Didn't pass".
    @Test func aFailureSwitchesTheFeatureOff() throws {
        let rig = SetupRig(consent: [.adapterControl])
        try rig.store.enable(.adapterControl, evidence: "hand-written", stamp: setupIdentity.stamp)
        rig.checks[.adapterControl] = { _, _ in .failed("the battery kept charging") }
        let svc = rig.service()
        let r = svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0)
        #expect(rig.store.record(.adapterControl)?.result == .failed)
        #expect(rig.policyOnDisk?.adapterControl == false)
        #expect(r.policy?.adapterControl == false)
    }

    /// A refusal or a stop says nothing about whether the feature works: what's on stays on.
    @Test func aRefusalLeavesTheFeatureAsItWas() throws {
        let rig = SetupRig(consent: [.adapterControl])
        try rig.store.enable(.adapterControl, evidence: "passed earlier", stamp: setupIdentity.stamp)
        rig.checks[.adapterControl] = { _, _ in .refused("plug in the charger first") }
        #expect(rig.runner.run(.adapterControl) == nil)
        #expect(rig.policyOnDisk?.adapterControl == true)
    }

    /// A refusal or a stop leaves a record that isn't a pass. The feature must stay on for the helper
    /// too, not only in the file: what the helper may write is decided by the policy file alone.
    @Test func aRefusedOrStoppedRunLeavesAWorkingFeatureWorking() throws {
        for outcome in [SetupCheckOutcome.refused("plug in the charger first"), .stopped("stopped from Plateau")] {
            let rig = SetupRig(consent: [.adapterControl])
            try rig.passedEarlier(.adapterControl)
            rig.checks[.adapterControl] = { _, _ in outcome }
            let svc = rig.service()
            _ = svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0)
            #expect(rig.store.record(.adapterControl)?.result != .passed, "the run was recorded")
            let r = svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)),
                                now: setupT0.addingTimeInterval(5))
            #expect(r.policy?.adapterControl == true && r.applied?.adapterEnabled == false, "\(outcome)")
        }
    }

    /// A check that fails while nothing can be saved (a full disk): the feature is off all the same, its
    /// row says it didn't pass, and both are saved once there's room again.
    @Test func aFailedCheckThatCantBeSavedStillSwitchesItsFeatureOff() throws {
        let rig = SetupRig(consent: [.adapterControl])
        try rig.passedEarlier(.adapterControl)
        rig.checks[.adapterControl] = { _, _ in .failed("the battery kept charging") }
        let svc = rig.service()
        rig.store.writeFile = { _, path, _ in throw FileWriteError(path: path, step: .write, errno: ENOSPC) }
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
        #expect(rig.policyOnDisk?.adapterControl == true, "nothing could be saved")
        let r = svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)),
                            now: setupT0.addingTimeInterval(5))
        #expect(r.policy?.adapterControl == false && r.applied?.adapterEnabled == true, "the charger isn't switched off")
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
        let row = svc.process(HelperRequest(command: .checkStatus), now: setupT0.addingTimeInterval(6)).setup?.state(.adapterControl)
        #expect(row?.record?.result == .failed && row?.record?.detail == "the battery kept charging", "the row says it didn't pass")
        // Room again: the next look saves both.
        rig.store.writeFile = FileTrust.writeAtomically(_:to:ownedByRoot:)
        _ = svc.process(HelperRequest(command: .status), now: setupT0.addingTimeInterval(10))
        #expect(rig.policyOnDisk?.adapterControl == false)
        #expect(rig.store.record(.adapterControl)?.result == .failed)
        let later = svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)),
                                now: setupT0.addingTimeInterval(15))
        #expect(later.policy?.adapterControl == false && rig.smc.keys["CHIE"]!.bytes == [0x00])
    }

    /// The same, when the failed check also left the charger off on record (its restore didn't read
    /// back): keeping the feature off never keeps the charger off. The next request switches it on.
    @Test func aFailedCheckThatCantBeSavedNeverKeepsTheChargerOff() throws {
        let rig = SetupRig(consent: [.adapterControl])
        try rig.passedEarlier(.adapterControl)
        rig.checks[.adapterControl] = { [unowned rig] _, _ in
            try? rig.chargerHeldOff()
            return .failed("the charger key didn't read back as on after the check (08); Plateau keeps it on record to restore")
        }
        let svc = rig.service()
        rig.store.writeFile = { _, path, _ in throw FileWriteError(path: path, step: .write, errno: ENOSPC) }
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x08])
        let r = svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)),
                            now: setupT0.addingTimeInterval(5))
        #expect(r.policy?.adapterControl == false && r.applied?.adapterEnabled == true)
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00], "switched back on")
        #expect(rig.controller?.hasOutstandingChanges == false)
    }

    @Test func onceAnHour() {
        let rig = SetupRig(consent: [.powerMode])
        rig.passing(.powerMode)
        #expect(rig.runner.run(.powerMode) == nil)
        rig.now = setupT0.addingTimeInterval(59 * 60)
        #expect(rig.runner.run(.powerMode)?.contains("hour") == true)
        rig.now = setupT0.addingTimeInterval(61 * 60)
        #expect(rig.runner.run(.powerMode) == nil)
        rig.now = setupT0.addingTimeInterval(62 * 60)
        #expect(rig.runner.run(.powerMode) != nil)
        rig.runner.stamp = "Mac16,7 macOS 26C91"
        #expect(rig.runner.run(.powerMode) == nil, "a new macOS build is checked at once")
    }

    @Test func applyRefusedWhileChecking() {
        let rig = SetupRig(consent: [.adapterControl])
        rig.passing(.adapterControl)
        rig.deferStart = true
        let svc = rig.service()
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
        let off = AppliedState(adapterEnabled: false)
        for req in [HelperRequest(command: .apply, state: off), HelperRequest(command: .setMacOSLimit, macOSLimit: 90),
                    HelperRequest(command: .restoreMacOSLimit),
                    HelperRequest(command: .setEnergyMode, energyMode: .low, energyModeSource: .battery)] {
            let r = svc.process(req, now: setupT0)
            #expect(!r.ok && r.error == "A setup check is running on this Mac", "\(req.command)")
        }
        rig.pending.removeFirst()()
        #expect(svc.process(HelperRequest(command: .apply, state: .safeDefault), now: setupT0).ok)
    }

    @Test func switchOffUndoesThenDisables() throws {
        let rig = SetupRig(consent: [.adapterControl])
        rig.passing(.adapterControl)
        #expect(rig.runner.run(.adapterControl) == nil)
        var onWhenUndone: Bool?
        let ok = rig.runner.switchOff(.adapterControl, undo: { onWhenUndone = rig.policyOnDisk?.adapterControl; return true })
        #expect(ok == nil)
        #expect(onWhenUndone == true, "undone before the policy entry goes off")
        #expect(rig.policyOnDisk?.adapterControl == false)
        #expect(rig.store.record(.adapterControl)?.switchedOffByYou == true)
    }

    @Test func switchOffThatCantUndoLeavesItOn() {
        let rig = SetupRig(consent: [.adapterControl])
        rig.passing(.adapterControl)
        #expect(rig.runner.run(.adapterControl) == nil)
        let why = rig.runner.switchOff(.adapterControl, undo: { false })
        #expect(why != nil)
        #expect(rig.policyOnDisk?.adapterControl == true)
        #expect(rig.store.record(.adapterControl)?.switchedOffByYou == false)
    }

    @Test func switchOffThroughTheServiceReloadsThePolicy() {
        let rig = SetupRig(consent: [.adapterControl])
        rig.passing(.adapterControl)
        let svc = rig.service()
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).policy?.adapterControl == true)
        #expect(svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)), now: setupT0).ok)
        let r = svc.process(HelperRequest(command: .switchOff, setupFeature: .adapterControl), now: setupT0)
        #expect(r.ok && r.policy?.adapterControl == false)
        #expect(svc.controller?.current.adapterEnabled == true, "the charger was switched back on first")
    }

    /// Switching off doesn't withdraw consent; "Check and switch on" runs the check again.
    @Test func runAfterSwitchOffIsAllowed() {
        let rig = SetupRig(consent: [.adapterControl])
        rig.passing(.adapterControl)
        #expect(rig.runner.run(.adapterControl) == nil)
        #expect(rig.runner.switchOff(.adapterControl, undo: { true }) == nil)
        rig.now = setupT0.addingTimeInterval(2 * 3600)
        #expect(rig.runner.run(.adapterControl) == nil)
        let record = rig.store.record(.adapterControl)
        #expect(record?.result == .passed && record?.switchedOffByYou == false)
        #expect(rig.policyOnDisk?.adapterControl == true)
    }

    /// An unplugged charger is a condition not met, never a failure.
    @Test func unpluggedIsRefusedNotFailed() {
        let rig = SetupRig(consent: [.adapterControl])
        rig.checks[.adapterControl] = { _, _ in .refused("plug in the charger first") }
        #expect(rig.runner.run(.adapterControl) == nil)
        let record = rig.store.record(.adapterControl)
        #expect(record?.result == .refused && record?.detail == "plug in the charger first")
        #expect(rig.policyOnDisk?.adapterControl != true)
    }

    @Test func stopReachesTheRunningCheck() {
        let rig = SetupRig(consent: [.adapterControl])
        rig.checks[.adapterControl] = { stop, _ in .stopped(stop.reason ?? "not stopped") }
        rig.deferStart = true
        #expect(rig.runner.run(.adapterControl) == nil)
        rig.runner.stop(why: "stopped from Plateau")
        rig.pending.removeFirst()()
        #expect(rig.store.record(.adapterControl)?.result == .stopped)
        #expect(rig.store.record(.adapterControl)?.detail == "stopped from Plateau")
    }

    /// In the daemon each check has its own controller; what it leaves on record must show in the
    /// service's replies once it ends.
    @Test func serviceSeesWhatACheckLeftOnRecord() {
        let rig = SetupRig(consent: [.adapterControl])
        let folder = rig.folder
        rig.checks[.adapterControl] = { [unowned rig] _, _ in
            let own = SMCController(smc: rig.smc, probe: HardwareProber.probe(smc: rig.smc), policy: .disabled, policyNote: "check",
                                    store: HelperStateStore(path: folder + "/helper-state.json", requireRootOwner: false),
                                    batteryPercent: { 80 })
            try? own.recordForVerification(.adapter)       // as if its restore failed
            return .failed("the charger key didn't read back as on")
        }
        let svc = rig.service()
        _ = svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0)
        let r = svc.process(HelperRequest(command: .status), now: setupT0)
        #expect(r.applied?.adapterEnabled == false, "the record says the charger may still be off")
    }

    /// With no request after the check, the watchdog still sees what it left on record,
    /// so a lost app's fallback (and the floor) act on the charger the check couldn't put back.
    @Test func theWatchdogSeesWhatACheckLeftOnRecord() {
        let rig = SetupRig(consent: [.adapterControl])
        let folder = rig.folder
        rig.checks[.adapterControl] = { [unowned rig] _, _ in
            let own = SMCController(smc: rig.smc, probe: HardwareProber.probe(smc: rig.smc), policy: .disabled, policyNote: "check",
                                    store: HelperStateStore(path: folder + "/helper-state.json", requireRootOwner: false),
                                    batteryPercent: { 80 })
            try? own.recordForVerification(.adapter)       // as if its restore failed
            rig.smc.keys["CHIE"] = (rig.smc.keys["CHIE"]!.type, [0x08])
            return .failed("the charger key didn't read back as on")
        }
        rig.deferStart = true                                // ends on its own thread, after the reply
        let svc = rig.service()
        _ = svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0)
        rig.pending.removeFirst()()
        let acted = svc.watchdogTick(now: setupT0.addingTimeInterval(HelperIPC.heartbeatTimeout + 1))
        #expect(acted.contains(.heartbeatLost))
        #expect(rig.smc.keys["CHIE"]?.1 == [0x00], "the charger is back on")
    }

    @Test func progressKeepsTheLast200Lines() {
        let rig = SetupRig(consent: [.powerMode])
        rig.checks[.powerMode] = { _, log in for i in 1...250 { log("line \(i)") }; return .failed("no") }
        #expect(rig.runner.run(.powerMode) == nil)
        let lines = rig.store.record(.powerMode)?.lines ?? []
        #expect(lines.count == 200 && lines.first == "line 51" && lines.last == "line 250")
    }
}

@Suite("Setup checks stop safely")
struct SetupCheckSafetyTests {
    @Test func sleepStopsTheCheckFirst() throws {
        let rig = SetupRig(consent: [.adapterControl])
        rig.midwayChargerCheck()
        let svc = rig.service()
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
        try rig.chargerHeldOff()
        #expect(svc.systemWillSleep(now: setupT0.addingTimeInterval(30)))
        #expect(rig.events == ["check saw stop: the Mac went to sleep", "check restored"])
        #expect(!rig.serviceLog.contains("before sleep: charger switched back on"), "the check restored it, not the sleep path")
        let record = rig.store.record(.adapterControl)
        #expect(record?.result == .stopped && record?.detail == "the Mac went to sleep")
        #expect(rig.runner.running == nil)
    }

    /// A check that switches the charger off must not start once sleep is under way
    /// (its thread would freeze with the charger off), nor without sleep notifications, as `apply` refuses.
    @Test func noCheckStartsWhileTheMacGoesToSleep() throws {
        let rig = SetupRig(consent: [.adapterControl])
        rig.midwayChargerCheck()
        let svc = rig.service()
        #expect(svc.systemWillSleep(now: setupT0))
        let r = svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0.addingTimeInterval(1))
        #expect(!r.ok && rig.runner.running == nil)
        svc.systemHasPoweredOn()
        let blind = rig.service()
        blind.sleepGuardAvailable = false
        let r2 = blind.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0.addingTimeInterval(2))
        #expect(!r2.ok && rig.runner.running == nil)
    }

    @Test func lostAppStopsTheCheck() throws {
        let rig = SetupRig(consent: [.adapterControl])
        rig.midwayChargerCheck()
        let svc = rig.service()
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
        svc.watchdogTick(now: setupT0.addingTimeInterval(HelperIPC.heartbeatTimeout - 1))
        #expect(rig.runner.running != nil, "still within the timeout")
        svc.watchdogTick(now: setupT0.addingTimeInterval(HelperIPC.heartbeatTimeout + 1))
        rig.pending.removeFirst()()
        let record = rig.store.record(.adapterControl)
        #expect(record?.result == .stopped && record?.detail == "Plateau stopped answering")
    }

    /// The stop Plateau sends as it quits is recorded as cut short, so
    /// the check runs again later; the person's Stop stays theirs.
    @Test func aStopSentAsPlateauQuitsIsntThePersons() {
        for quitting in [true, false] {
            let rig = SetupRig(consent: [.adapterControl])
            rig.midwayChargerCheck()
            let svc = rig.service()
            #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
            _ = svc.process(HelperRequest(command: .stopCheck, appQuitting: quitting ? true : nil), now: setupT0.addingTimeInterval(5))
            rig.pending.removeFirst()()
            let record = rig.store.record(.adapterControl)
            #expect(record?.result == .stopped)
            #expect(record?.detail == (quitting ? CheckRecord.stoppedByQuitting : CheckRecord.stoppedByYou))
            #expect(SetupScheduler.needsCheck(record, stamp: rig.identity.stamp) == quitting)
        }
    }

    @Test func checkStatusPollsKeepTheCheckAlive() {
        let rig = SetupRig(consent: [.adapterControl])
        rig.midwayChargerCheck()
        let svc = rig.service()
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
        let later = setupT0.addingTimeInterval(HelperIPC.heartbeatTimeout - 10)
        #expect(svc.process(HelperRequest(command: .checkStatus), now: later).setup?.running?.feature == .adapterControl)
        svc.watchdogTick(now: later.addingTimeInterval(HelperIPC.heartbeatTimeout - 1))
        rig.pending.removeFirst()()
        #expect(rig.store.record(.adapterControl)?.detail == "not stopped")
    }

    /// A limit check has its own limit in the preferences for a while: the app never takes that for one
    /// somebody chose.
    @Test func thePreferencesArentReportedWhileACheckRuns() {
        let rig = SetupRig(consent: [.macOSChargeLimit])
        rig.passing(.macOSChargeLimit)
        rig.deferStart = true
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let svc = rig.service(prefs: prefs)
        #expect(svc.process(HelperRequest(command: .status), now: setupT0).macOSLimitPrefs?.limit == 80)
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .macOSChargeLimit), now: setupT0).ok)
        prefs.values = MCLValues(featureState: 1, limit: 90)
        #expect(svc.process(HelperRequest(command: .status), now: setupT0).macOSLimitPrefs == nil)
        rig.pending.removeFirst()()
        #expect(svc.process(HelperRequest(command: .status), now: setupT0).macOSLimitPrefs?.limit == 90)
    }

    /// With no check running, setup requests (a script polling checkStatus) must
    /// not keep a dead app's charger-off alive; only `apply` counts then, as SAFETY §3 says.
    @Test func setupPollsWithNoCheckRunningDontKeepADischargeAlive() throws {
        let rig = SetupRig(consent: [.adapterControl])
        try rig.store.enable(.adapterControl, evidence: "checked", stamp: setupIdentity.stamp)
        let svc = rig.service()
        rig.controller?.reloadPolicy()
        let r = svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)), now: setupT0)
        #expect(r.ok && r.applied?.adapterEnabled == false)
        _ = svc.process(HelperRequest(command: .checkStatus), now: setupT0.addingTimeInterval(60))
        #expect(svc.watchdogTick(now: setupT0.addingTimeInterval(95)).contains(.heartbeatLost))
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
    }

    /// A check that fails switches its feature off on the check's thread; the
    /// very next request must already act under that, not under the policy from before.
    @Test func aFailedCheckSwitchesTheFeatureOffBeforeTheNextRequestActs() throws {
        let rig = SetupRig(consent: [.adapterControl])
        try rig.passedEarlier(.adapterControl)
        rig.deferStart = true
        rig.checks[.adapterControl] = { _, _ in .failed("the charger kept charging") }
        let svc = rig.service()
        rig.controller?.reloadPolicy()
        #expect(rig.controller?.policy.adapterControl == true)
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
        rig.pending.removeFirst()()                     // the check runs and fails on its own thread
        #expect(rig.policyOnDisk?.adapterControl == false)
        let r = svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)),
                            now: setupT0.addingTimeInterval(5))
        #expect(r.applied?.adapterEnabled == true, "the charger stays on")
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x00])
    }

    /// The check passes on its own thread (policy written, then the
    /// record); the very next request must already find the feature on.
    @Test func theFirstRequestAfterAPassFindsTheFeatureOn() throws {
        let rig = SetupRig(consent: [.adapterControl])
        rig.deferStart = true
        rig.passing(.adapterControl)
        let svc = rig.service()
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
        rig.pending.removeFirst()()                     // the check runs and passes on its own thread
        let r = svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)), now: setupT0.addingTimeInterval(5))
        #expect(r.ok && r.policy?.adapterControl == true && r.applied?.adapterEnabled == false, "\(r.error ?? "")")
        #expect(rig.smc.keys["CHIE"]!.bytes == [0x08])
    }

    /// The update that ships this, end to end: the policy on disk has Energy Mode on from version 1 of
    /// its check, which is at 2 now. The helper loads it off and says why; the check runs again and
    /// passes; the next request finds it on, with the new version in the file.
    @Test func afterACheckChangesItsFeatureIsOffUntilTheNewCheckPasses() throws {
        let rig = SetupRig(consent: [.powerMode])
        try rig.passedEarlier(.powerMode, checkVersion: 1)
        #expect(rig.policyOnDisk?.powerMode == true && rig.policyOnDisk?.checkVersions.isEmpty == true)
        rig.passing(.powerMode)
        let svc = rig.service()
        rig.controller?.reloadPolicy()
        let before = svc.process(HelperRequest(command: .status), now: setupT0)
        #expect(before.policy?.powerMode == false)
        #expect(before.policyNote?.contains("disabled until the new check passes: powerMode") == true, "\(before.policyNote ?? "")")
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .powerMode), now: setupT0).ok)
        let after = svc.process(HelperRequest(command: .status), now: setupT0.addingTimeInterval(5))
        #expect(after.policy?.powerMode == true)
        #expect(rig.policyOnDisk?.checkVersions["powerMode"] == SetupFeature.powerMode.checkVersion)
    }

    @Test func terminateWaitsForTheRestore() throws {
        let rig = SetupRig(consent: [.adapterControl])
        rig.midwayChargerCheck()
        var ctlLog: [String] = []
        let svc = rig.service()
        rig.controller?.logSink = { ctlLog.append($0) }
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .adapterControl), now: setupT0).ok)
        try rig.chargerHeldOff()
        #expect(svc.terminate(why: "SIGTERM"))
        #expect(rig.events.first == "check saw stop: SIGTERM")
        #expect(ctlLog.contains { $0.hasPrefix("rollback (check restore): adapter re-enabled") })
        #expect(!ctlLog.contains { $0.hasPrefix("rollback (SIGTERM)") }, "nothing left for the shutdown rollback")
        #expect(rig.store.record(.adapterControl)?.result == .stopped)
    }

    /// A watch that ran out while the percentage stood still showed no fault: once macOS has the limit
    /// back it counts as cut short, which the app runs again by itself.
    @Test func aRestoreThatOnlyRanOutOfTimeRunsAgainLater() throws {
        let rig = SetupRig(consent: [.macOSChargeLimit])
        let why = "600 s \(MacOSLimitVerification.noPercentChange); macOS still reported 90%"
        rig.checks[.macOSChargeLimit] = { _, _ in SetupCheckOutcome(.init(outcome: .restoreUnconfirmed(why), target: 90, form: .limitOn)) }
        let svc = rig.service(prefs: FakeMacOSLimit(state: 1, limit: 80))
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .macOSChargeLimit), now: setupT0).ok)
        #expect(rig.store.record(.macOSChargeLimit)?.result == .restoring)
        rig.limitReports = [80]
        rig.now = setupT0.addingTimeInterval(60)
        svc.watchdogTick(now: Date(timeIntervalSinceReferenceDate: 5_060))
        let record = rig.store.record(.macOSChargeLimit)
        #expect(record?.result == .stopped && record?.detail == "macOS took the limit back late")
        #expect(SetupScheduler.needsCheck(record, stamp: record?.stamp ?? ""))
    }

    @Test func restoringIsFollowed() throws {
        let rig = SetupRig(consent: [.macOSChargeLimit])
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        rig.checks[.macOSChargeLimit] = { [unowned rig] _, _ in
            try? rig.controller?.setCheckRestore(MCLValues(featureState: 1, limit: 80))
            return .restoring("macOS still reports 90%")
        }
        let svc = rig.service(prefs: prefs)
        #expect(svc.process(HelperRequest(command: .runCheck, setupFeature: .macOSChargeLimit), now: setupT0).ok)
        #expect(rig.store.record(.macOSChargeLimit)?.result == .restoring)
        rig.limitReports = [90, 90, 80]
        // The daemon's service runs on a monotonic clock; records carry wall-clock times.
        func mono(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: 5_000 + seconds) }
        for (seconds, reads) in [(30.0, 0), (60, 1), (90, 1), (120, 2), (180, 3)] {
            rig.now = setupT0.addingTimeInterval(seconds)
            _ = svc.process(HelperRequest(command: .checkStatus), now: mono(seconds))
            svc.watchdogTick(now: mono(seconds))
            #expect(rig.limitReads == reads, "at \(seconds) s")
        }
        let record = rig.store.record(.macOSChargeLimit)
        #expect(record?.result == .failed && record?.detail == "macOS took the limit back late")
        #expect(rig.controller?.checkRestore == nil)
        rig.now = setupT0.addingTimeInterval(300)
        svc.watchdogTick(now: mono(300))
        #expect(rig.limitReads == 3, "nothing left to follow")
    }
}
