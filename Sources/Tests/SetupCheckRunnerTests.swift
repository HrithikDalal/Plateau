import Foundation
import Testing

private let setupT0 = Date(timeIntervalSince1970: 1_800_000_000)
private let setupIdentity = MachineIdentity(model: "Mac16,7", osBuild: "26C62")

/// A temp setup folder, a runner with fake checks, and (on request) a helper service around them.
final class SetupRig {
    let folder: String
    let store: SetupStore
    var now = setupT0
    /// When true, a started check waits in `pending` until the test runs it.
    var deferStart = false
    var pending: [() -> Void] = []
    var checks: [SetupFeature: SetupCheck] = [:]
    lazy var runner = SetupCheckRunner(
        store: store, checks: checks, stamp: setupIdentity.stamp, helperSource: "test",
        clock: { [unowned self] in now },
        start: { [unowned self] work in if deferStart { pending.append(work) } else { work() } })

    init(consent: [SetupFeature]?) {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-setup-run-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        store = SetupStore(folder: folder, requireRoot: false)
        if let consent {
            try? JSONEncoder().encode(SetupConsent(features: consent)).write(to: URL(fileURLWithPath: store.consentPath))
        }
    }

    func passing(_ f: SetupFeature, evidence: String = "checked") { checks[f] = { _, log in log("ran"); return .passed(evidence: evidence) } }

    var policyOnDisk: WritePolicy? {
        (try? Data(contentsOf: URL(fileURLWithPath: store.policyPath))).flatMap { try? JSONDecoder().decode(WritePolicy.self, from: $0) }
    }

    func service() -> HelperService {
        let smc = FakeSMC.thisMac()
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: .disabled, policyNote: "test",
                                store: HelperStateStore(path: folder + "/helper-state.json", requireRootOwner: false),
                                batteryPercent: { 80 })
        let path = store.policyPath
        ctl.policyLoader = {
            WritePolicy.load(data: try? Data(contentsOf: URL(fileURLWithPath: path)), ownerUID: 0, mode: 0o644, identity: setupIdentity)
        }
        return HelperService(controller: ctl, now: setupT0, setLowPowerMode: { _, _ in 0 }, setup: runner)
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
                    HelperRequest(command: .setEnergyMode, energyMode: .low, energyModeSource: .battery),
                    HelperRequest(command: .setLowPowerMode, lowPowerMode: true, lowPowerModeSource: .battery)] {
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

    /// Call 2: switching off doesn't withdraw consent; "Check and switch on" runs the check again.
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

    @Test func ledNeedsARecentSequence() {
        let rig = SetupRig(consent: [.magsafeLED])
        rig.passing(.magsafeLED, evidence: "green, orange and off written and read back")
        #expect(rig.runner.confirmLED(looked: true) != nil, "no sequence yet")
        #expect(rig.runner.run(.magsafeLED) == nil)
        #expect(rig.store.record(.magsafeLED)?.result == .passed)
        #expect(rig.policyOnDisk?.magsafeLED != true, "the sequence alone doesn't switch it on")
        rig.now = setupT0.addingTimeInterval(11 * 60)
        #expect(rig.runner.confirmLED(looked: true) != nil, "more than 10 minutes ago")
        rig.now = setupT0.addingTimeInterval(5 * 60)
        #expect(rig.runner.confirmLED(looked: true) == nil)
        #expect(rig.policyOnDisk?.magsafeLED == true)
    }

    @Test func ledThatDidntMatchStaysOff() {
        let rig = SetupRig(consent: [.magsafeLED])
        rig.passing(.magsafeLED)
        #expect(rig.runner.run(.magsafeLED) == nil)
        #expect(rig.runner.confirmLED(looked: false) == nil)
        let record = rig.store.record(.magsafeLED)
        #expect(record?.result == .failed && record?.detail == "You said the light didn't match")
        #expect(rig.policyOnDisk?.magsafeLED != true)
        #expect(rig.runner.confirmLED(looked: true) != nil, "a failed sequence can't be confirmed")
    }

    /// Review Focus 3: an unplugged charger is a condition not met, never a failure.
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

    @Test func progressKeepsTheLast200Lines() {
        let rig = SetupRig(consent: [.powerMode])
        rig.checks[.powerMode] = { _, log in for i in 1...250 { log("line \(i)") }; return .failed("no") }
        #expect(rig.runner.run(.powerMode) == nil)
        let lines = rig.store.record(.powerMode)?.lines ?? []
        #expect(lines.count == 200 && lines.first == "line 51" && lines.last == "line 250")
    }
}
