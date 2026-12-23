import Foundation
import Testing

/// In-memory SMC: records every write and can fail on demand. No hardware involved.
final class FakeSMC: SMCAccess {
    var keys: [String: (type: String, bytes: [UInt8])]
    var writes: [(key: String, bytes: [UInt8])] = []
    var failingKeys: Set<String> = []
    /// Per-write fault injection: throw, or report success without changing the value.
    var failWrite: (String, [UInt8]) -> Bool = { _, _ in false }
    var ignoreWrite: (String, [UInt8]) -> Bool = { _, _ in false }
    var reads: [String] = []
    /// Per-read fault injection: the key can't be read.
    var failRead: (String) -> Bool = { _ in false }
    /// Called just before each write is applied (used to assert ordering).
    var beforeWrite: (String) -> Void = { _ in }

    init(keys: [String: (type: String, bytes: [UInt8])]) { self.keys = keys }

    /// This development Mac's profile: CHIE (no key to pause charging), and ACLC (the MagSafe light, value 02),
    /// which Plateau no longer reads or writes.
    static func thisMac() -> FakeSMC {
        FakeSMC(keys: ["CHIE": ("hex_", [0x00]), "ACLC": ("ui8 ", [0x02]), "TB0T": ("flt ", [0x98, 0x99, 0xc9, 0x41])])
    }

    /// Keys whose key-info lookup fails with an error other than "not found" (as bf keys do without root).
    var unreadableKeys: Set<String> = []

    func keyInfo(_ key: String) throws -> SMC.KeyInfo {
        // As the real SMC can fail on a present key: the call itself fails (0x84 means "not found").
        if unreadableKeys.contains(key) { throw SMC.SMCError.callFailed(5) }
        guard let k = keys[key] else { throw SMC.SMCError.keyNotFound(key) }
        return SMC.KeyInfo(size: k.bytes.count, type: k.type)
    }
    func read(_ key: String) throws -> (info: SMC.KeyInfo, bytes: [UInt8]) {
        reads.append(key)
        if failRead(key) { throw SMC.SMCError.callFailed(5) }
        return (try keyInfo(key), keys[key]!.bytes)
    }
    func write(_ key: String, bytes: [UInt8]) throws {
        guard keys[key] != nil else { throw SMC.SMCError.keyNotFound(key) }
        if failingKeys.contains(key) || failWrite(key, bytes) { throw SMC.SMCError.smcResult(0x85) }
        beforeWrite(key)
        if ignoreWrite(key, bytes) { writes.append((key, bytes)); return }
        keys[key]!.bytes = bytes
        writes.append((key, bytes))
    }
}

@Suite("Helper safety (fake SMC)")
struct HelperSafetyTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-tests-\(UUID().uuidString)").path
    var store: HelperStateStore { HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false) }

    func make(_ smc: FakeSMC, policy: WritePolicy, battery: Int? = 80, store: HelperStateStore? = nil) -> SMCController {
        SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: policy, policyNote: "test",
                      store: store ?? self.store, batteryPercent: { battery })
    }

    private let dischargeRequest = AppliedState(adapterEnabled: false)

    @Test func probeMatchesThisMac() {
        let p = HardwareProber.probe(smc: FakeSMC.thisMac())
        #expect(p.adapterControl == .chie)
        #expect(p.temperatureKeys == ["TB0T"])
    }

    @Test func defaultPolicyWritesNothing() throws {
        let smc = FakeSMC.thisMac()
        let ctl = make(smc, policy: .disabled)
        let refused = try ctl.apply(dischargeRequest)
        #expect(smc.writes.isEmpty)
        #expect(refused.count == 1)
        #expect(ctl.current == .safeDefault)
    }

    @Test func dirtyIsRecordedBeforeTheWrite() throws {
        let smc = FakeSMC.thisMac()
        let st = store
        var recordedAtWrite: Set<String>?
        smc.beforeWrite = { key in if key == "CHIE" { recordedAtWrite = st.read().state.dirty } }
        let ctl = make(smc, policy: WritePolicy(adapterControl: true))
        try ctl.apply(AppliedState(adapterEnabled: false))
        #expect(recordedAtWrite?.contains("adapter") == true)
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
    }

    @Test func unsaveableRecordBlocksTheWrite() {
        let smc = FakeSMC.thisMac()
        let broken = HelperStateStore(path: "/dev/null/nope/helper-state.json", requireRootOwner: false)
        let ctl = make(smc, policy: WritePolicy(adapterControl: true), store: broken)
        #expect(throws: (any Error).self) { try ctl.apply(AppliedState(adapterEnabled: false)) }
        #expect(smc.writes.isEmpty, "no rollback record, no write")
    }

    @Test func floorRefusesDischargeWhenLowOrUnknown() {
        for level in [Optional(5), Optional(3), nil] {
            let smc = FakeSMC.thisMac()
            let ctl = make(smc, policy: WritePolicy(adapterControl: true), battery: level)
            #expect(throws: HelperError.belowFloor(level)) { try ctl.apply(AppliedState(adapterEnabled: false)) }
            #expect(smc.writes.isEmpty)
        }
    }

    @Test func watchdogFloorReenablesAdapter() throws {
        let smc = FakeSMC.thisMac()
        var level = 40
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: WritePolicy(adapterControl: true),
                                policyNote: "", store: store, batteryPercent: { level })
        try ctl.apply(AppliedState(adapterEnabled: false))
        #expect(!ctl.enforceFloor())
        level = 5
        #expect(ctl.enforceFloor())
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && ctl.current.adapterEnabled)
    }

    @Test func sleepReenablesAdapter() throws {
        let smc = FakeSMC.thisMac()
        let ctl = make(smc, policy: WritePolicy(adapterControl: true))
        try ctl.apply(AppliedState(adapterEnabled: false))
        ctl.prepareForSleep()
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
    }

    @Test func crashThenRestartRollsBack() throws {
        let smc = FakeSMC.thisMac()
        let first = make(smc, policy: WritePolicy(adapterControl: true))
        try first.apply(AppliedState(adapterEnabled: false))
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        // "Crash": the first controller is gone; a fresh one (helper restart) rolls back from disk.
        let second = make(smc, policy: .disabled)
        let restored = second.rollBack(why: "startup")
        #expect(smc.keys["CHIE"]!.bytes == [0x00], "adapter back on even though policy is now disabled")
        #expect(restored.count == 1)
        #expect(second.rollBack(why: "again").isEmpty, "nothing left to roll back")
    }

    /// The charger is recorded before it is written; the write fails. The record still lists the
    /// charger, and rollback confirms it on and clears it.
    @Test func failedWriteLeavesRollbackRecord() throws {
        let smc = FakeSMC.thisMac()
        let ctl = make(smc, policy: WritePolicy(adapterControl: true))
        smc.failingKeys = ["CHIE"]
        #expect(throws: (any Error).self) { try ctl.apply(AppliedState(adapterEnabled: false)) }
        #expect(ctl.hasOutstandingChanges)
        smc.failingKeys = []
        ctl.rollBack(why: "apply failed")
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!ctl.hasOutstandingChanges)
    }

    /// `--reset` and the uninstaller rely on this: a restore that fails leaves the record listing it,
    /// so `--reset` exits 1 and nothing gets removed.
    @Test func failedRestoreStaysOutstanding() throws {
        let smc = FakeSMC.thisMac()
        let ctl = make(smc, policy: WritePolicy(adapterControl: true))
        try ctl.apply(AppliedState(adapterEnabled: false))
        smc.failingKeys = ["CHIE"]
        #expect(ctl.rollBack(why: "manual --reset").isEmpty)
        #expect(ctl.hasOutstandingChanges && !ctl.current.adapterEnabled)
        smc.failingKeys = []
        #expect(ctl.rollBack(why: "manual --reset") == ["adapter re-enabled"])
        #expect(!ctl.hasOutstandingChanges)
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
    }

    /// A record from before the MagSafe light was removed, naming it and its byte: the light is left
    /// alone, and the charger is still restored.
    @Test func aRecordThatNamesTheLightNeverTouchesIt() throws {
        let smc = FakeSMC.thisMac()
        smc.keys["CHIE"]!.bytes = [0x08]
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data(#"{"schema":1,"dirty":["led","adapter"],"ledOriginal":7}"#.utf8).write(to: URL(fileURLWithPath: store.path))
        let ctl = make(smc, policy: .disabled)
        _ = ctl.rollBack(why: "startup")
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!smc.writes.contains { $0.key == "ACLC" } && !smc.reads.contains("ACLC"))
        #expect(smc.keys["ACLC"]!.bytes == [0x02])
        #expect(!ctl.hasOutstandingChanges)
    }

    @Test func corruptStateFileRollsBackDefaults() throws {
        let smc = FakeSMC.thisMac()
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: URL(fileURLWithPath: store.path))
        let ctl = make(smc, policy: .disabled)
        _ = ctl.rollBack(why: "startup")
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!smc.writes.contains { $0.key == "ACLC" })
        // An unreadable record is read as "the charger may be changed": it's switched on, the record
        // clears, and --reset (and with it the uninstaller) can succeed.
        #expect(!ctl.hasOutstandingChanges)
        #expect(!smc.writes.contains { $0.key.hasPrefix("CH") && $0.key != "CHIE" })
    }

    @Test func onlyWhitelistedKeysAreEverWritten() throws {
        let smc = FakeSMC.thisMac()
        smc.keys["CHLT"] = ("hex_", [0, 0, 0])   // undocumented key present on this Mac
        // The pause keys and the older charger key, as an older Mac has them: never touched.
        for key in ["CHTE", "CH0B", "CH0C", "CH0I"] { smc.keys[key] = ("ui8 ", [0x00]) }
        let all = WritePolicy(adapterControl: true, macOSChargeLimit: true, powerMode: true)
        let ctl = make(smc, policy: all)
        _ = try? ctl.apply(AppliedState(adapterEnabled: false))
        ctl.rollBack(why: "test")
        #expect(Set(smc.writes.map(\.key)).isSubset(of: ["CHIE"]))
        #expect(smc.keys["CHLT"]!.bytes == [0, 0, 0])
        #expect(!smc.reads.contains { ["CHTE", "CH0B", "CH0C", "CH0I"].contains($0) })
    }
}


/// The allowlist lives in the SMC layer itself, not only in its callers.
@Suite("SMC write allowlist")
struct SMCWriteAllowlistTests {
    @Test func onlyTheChargeKeysAreWritable() throws {
        #expect(SMCKeys.writable == ["CHIE"])
        for key in SMCKeys.writable { try SMCKeys.checkWritable(key) }
        for key in ["ACLC", "TB0T", "PSTR", "CHLT", "BCLM", "CHTE", "CH0B", "CH0C", "CH0I"] {
            #expect(throws: SMC.SMCError.self) { try SMCKeys.checkWritable(key) }
        }
    }
}
