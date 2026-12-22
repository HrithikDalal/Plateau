import Foundation
import Testing

@Suite("Setup checks: the MagSafe light sequence")
struct LEDSequenceTests {
    func rig(_ smc: FakeSMC = FakeSMC.thisMac()) -> (FakeSMC, SMCController, String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-led-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: .disabled, policyNote: "test",
                                store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false),
                                batteryPercent: { 80 })
        return (smc, ctl, dir)
    }

    @Test func allColoursReadBackAndOriginalRestored() {
        let (smc, ctl, _) = rig()
        var lines: [String] = []
        let ok = LEDSequence.run(ctl: ctl, stop: StopRequest(), wait: { _ in }, log: { lines.append($0) })
        #expect(ok)
        let aclc = smc.writes.filter { $0.key == "ACLC" }.map(\.bytes)
        #expect(aclc == [[SMCKeys.ledByte(.green)], [SMCKeys.ledByte(.orange)], [SMCKeys.ledByte(.off)], [0x02]])
        #expect(smc.keys["ACLC"]!.bytes == [0x02])
        #expect(!ctl.hasOutstandingChanges)
    }

    @Test func aReadBackMismatchFails() {
        let (smc, ctl, _) = rig()
        smc.ignoreWrite = { key, bytes in key == "ACLC" && bytes == [SMCKeys.ledByte(.orange)] }
        let ok = LEDSequence.run(ctl: ctl, stop: StopRequest(), wait: { _ in }, log: { _ in })
        #expect(!ok)
        #expect(smc.keys["ACLC"]!.bytes == [0x02], "original restored")
        #expect(!smc.writes.contains { $0.key == "ACLC" && $0.bytes == [SMCKeys.ledByte(.off)] }, "stops at the mismatch")
    }

    @Test func refusesOnAnOutstandingChargerChange() throws {
        let (smc, ctl, _) = rig()
        try ctl.recordForVerification(.adapter)
        let ok = LEDSequence.run(ctl: ctl, stop: StopRequest(), wait: { _ in }, log: { _ in })
        #expect(!ok)
        #expect(!smc.writes.contains { $0.key == "ACLC" })
    }

    @Test func runsBesidePlateausOwnLimit() throws {
        let (_, ctl, _) = rig()
        try ctl.recordForVerification(.macOSLimit)
        #expect(LEDSequence.run(ctl: ctl, stop: StopRequest(), wait: { _ in }, log: { _ in }))
    }

    @Test func aStopEndsItAndRestores() {
        let (smc, ctl, _) = rig()
        let stop = StopRequest()
        let ok = LEDSequence.run(ctl: ctl, stop: stop, wait: { _ in stop.request("the Mac went to sleep") }, log: { _ in })
        #expect(!ok)
        #expect(smc.keys["ACLC"]!.bytes == [0x02])
    }
}

@Suite("Setup checks: what each check's result becomes")
struct SetupCheckOutcomeTests {
    typealias Limit = MacOSLimitVerification
    @Test func limitCheckOutcomes() {
        #expect(SetupCheckOutcome(Limit.Report(outcome: .pass, target: 90, form: .limitOn)).isPass)
        #expect(SetupCheckOutcome(Limit.Report(outcome: .refused("plug in the charger first"))) == .refused("plug in the charger first"))
        // Review Focus 3: an unplug mid-check is a condition, not a failure.
        #expect(SetupCheckOutcome(Limit.Report(outcome: .inconclusive(Limit.unpluggedNote))) == .refused("plug in the charger first"))
        #expect(SetupCheckOutcome(Limit.Report(outcome: .inconclusive("no response"))) == .failed("no response"))
        #expect(SetupCheckOutcome(Limit.Report(outcome: .interrupted("the Mac went to sleep"))) == .stopped("the Mac went to sleep"))
        #expect(SetupCheckOutcome(Limit.Report(outcome: .restoreUnconfirmed("cap"))) == .restoring("cap"))
        #expect(SetupCheckOutcome(Limit.Report(outcome: .restoreNotApplied("late"))) == .restoring("late"))
        guard case .failed = SetupCheckOutcome(Limit.Report(outcome: .restoreFailed("preferences not restored"))) else {
            Issue.record("a restore that failed is a failure"); return
        }
    }

    @Test func chargerCheckOutcomes() {
        typealias Charger = AdapterVerification
        #expect(SetupCheckOutcome(Charger.Report(outcome: .pass)).isPass)
        #expect(SetupCheckOutcome(Charger.Report(outcome: .refused("Plug in the charger first."))) == .refused("Plug in the charger first."))
        #expect(SetupCheckOutcome(Charger.Report(outcome: .inconclusive(Charger.disconnectedNote))) == .refused("plug in the charger first"))
        #expect(SetupCheckOutcome(Charger.Report(outcome: .inconclusive("no drain"))) == .failed("no drain"))
        #expect(SetupCheckOutcome(Charger.Report(outcome: .interrupted("signal 2"))) == .stopped("signal 2"))
        guard case .failed = SetupCheckOutcome(Charger.Report(outcome: .restoreFailed([0x08]))) else {
            Issue.record("a restore that failed is a failure"); return
        }
    }
}
