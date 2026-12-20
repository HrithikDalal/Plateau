import Foundation
import Testing

/// Engineer E5: the helper's probe can be refreshed. A key that couldn't be read when the helper started
/// (or that only a rollback's fresh probe found) used to refuse every later write until a restart.
@Suite("Helper probe: refreshed when a write needs a key it couldn't read")
struct ProbeRefreshTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-probe-\(UUID().uuidString)").path
    var store: HelperStateStore { HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false) }

    final class Lines { var all: [String] = [] }

    /// A controller started with whatever the SMC lets the probe read right now.
    func start(_ smc: FakeSMC, policy: WritePolicy, lines: Lines = Lines()) -> SMCController {
        let outcome = HardwareProber.examine(smc: smc)
        let ctl = SMCController(smc: smc, probe: outcome.probe, policy: policy, policyNote: "test", store: store,
                                batteryPercent: { 80 }, probeUnreadable: outcome.unreadable)
        ctl.logSink = { lines.all.append($0) }
        return ctl
    }

    @Test func aChargerKeyUnreadableAtStartIsFoundWhenAWriteNeedsIt() throws {
        let smc = FakeSMC.thisMac()
        smc.unreadableKeys = ["CHIE"]
        let lines = Lines()
        let ctl = start(smc, policy: WritePolicy(adapterControl: true), lines: lines)
        #expect(ctl.probe.adapterControl == nil, "unreadable at start: unknown, not wrong")
        smc.unreadableKeys = []
        try ctl.apply(AppliedState(adapterEnabled: false))
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        #expect(ctl.probe.adapterControl == .chie, "and kept")
        #expect(lines.all.contains { $0.contains("probe refreshed") && $0.contains("adapter=CHIE") })
        try ctl.apply(.safeDefault)
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && ctl.outstandingChanges.isEmpty)
    }

    @Test func aKeyStillUnreadableRefusesAsBeforeAndWritesNothing() {
        let smc = FakeSMC.thisMac()
        smc.unreadableKeys = ["CHIE"]
        let ctl = start(smc, policy: WritePolicy(adapterControl: true))
        #expect(throws: HelperError.unsupported("No adapter-control key on this Mac")) {
            try ctl.apply(AppliedState(adapterEnabled: false))
        }
        #expect(smc.writes.isEmpty && ctl.probe.adapterControl == nil)
    }

    @Test func aKeyTheSMCSaysIsMissingIsNotLookedForAgain() {
        let smc = FakeSMC(keys: ["ACLC": ("ui8 ", [0x02])])
        let lines = Lines()
        let ctl = start(smc, policy: WritePolicy(adapterControl: true), lines: lines)
        #expect(throws: HelperError.self) { try ctl.apply(AppliedState(adapterEnabled: false)) }
        #expect(!lines.all.contains { $0.contains("probe refreshed") })
        #expect(smc.writes.isEmpty)
    }

    /// The case E5 names: the charger off on record, its key unreadable when the helper restarted, so the
    /// start-up rollback left it on record. Once the key reads again, sleep (and the floor) switch it on.
    @Test func sleepAndTheFloorReachAKeyThatWasUnreadableAtStart() throws {
        let smc = FakeSMC.thisMac()
        try start(smc, policy: WritePolicy(adapterControl: true)).apply(AppliedState(adapterEnabled: false))
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        // Restart with the key unreadable: nothing can be restored yet.
        smc.unreadableKeys = ["CHIE"]
        let after = start(smc, policy: WritePolicy(adapterControl: true))
        after.rollBack(why: "startup")
        #expect(smc.keys["CHIE"]!.bytes == [0x08] && after.outstandingChanges == ["adapter"])
        smc.unreadableKeys = []
        #expect(after.prepareForSleep(), "sleep finds the key and switches the charger on")
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && after.outstandingChanges.isEmpty)

        // The floor too.
        try after.apply(AppliedState(adapterEnabled: false))
        smc.unreadableKeys = ["CHIE"]
        let third = SMCController(smc: smc, probe: HardwareProber.examine(smc: smc).probe, policy: WritePolicy(adapterControl: true),
                                  policyNote: "", store: store, batteryPercent: { 4 })
        #expect(!third.current.adapterEnabled, "the record says off")
        smc.unreadableKeys = []
        #expect(third.enforceFloor())
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
    }

    /// The other case E5 names: a rollback's fresh probe found the key and restored the charger; later
    /// writes now use that key instead of refusing until a restart.
    @Test func whatARollbacksFreshProbeFoundIsKept() throws {
        let smc = FakeSMC.thisMac()
        try start(smc, policy: WritePolicy(adapterControl: true)).apply(AppliedState(adapterEnabled: false))
        smc.unreadableKeys = ["CHIE"]
        let after = start(smc, policy: WritePolicy(adapterControl: true))
        smc.unreadableKeys = []
        after.rollBack(why: "startup")
        #expect(smc.keys["CHIE"]!.bytes == [0x00], "restored through the key the fresh probe found")
        try after.apply(AppliedState(adapterEnabled: false))
        #expect(smc.keys["CHIE"]!.bytes == [0x08], "a later discharge works without a restart")
    }

    /// Fail safe: a refresh only fills gaps. A known charger key that fails to read just as another key
    /// is looked for again is kept, so the charger can still be switched back on through it.
    @Test func aKnownMechanismIsNeverDroppedByALaterProbe() throws {
        let smc = FakeSMC(keys: ["CHIE": ("hex_", [0x00]), "CHTE": ("ui32", [0, 0, 0, 0]), "ACLC": ("ui8 ", [0x02])])
        smc.unreadableKeys = ["CHTE"]
        let ctl = start(smc, policy: WritePolicy(adapterControl: true, chargeInhibit: true))
        #expect(ctl.probe.adapterControl == .chie && ctl.probe.chargeInhibit == nil)
        try ctl.apply(AppliedState(adapterEnabled: false))
        smc.unreadableKeys = ["CHIE"]
        smc.failRead = { $0 == "CHIE" }
        try ctl.apply(AppliedState(allowCharging: false, adapterEnabled: false))
        #expect(ctl.probe.chargeInhibit == .chte, "the gap was filled")
        #expect(ctl.probe.adapterControl == .chie, "the known key was kept, though it didn't read just then")
        smc.unreadableKeys = []
        smc.failRead = { _ in false }
        ctl.rollBack(why: "test")
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && smc.keys["CHTE"]!.bytes == [0, 0, 0, 0])
        #expect(ctl.outstandingChanges.isEmpty)
    }
}
