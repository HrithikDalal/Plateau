import Foundation
import Testing

private func batchStore() -> HelperStateStore {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-batch-\(UUID().uuidString)").path
    var s = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
    s.lockTimeout = 0.5
    return s
}

private func ctl(_ smc: FakeSMC, _ store: HelperStateStore, battery: @escaping () -> Int? = { 80 },
                 logs: LogBox? = nil) -> SMCController {
    let c = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: WritePolicy(adapterControl: true),
                          policyNote: "test", store: store, batteryPercent: battery)
    if let logs { c.logSink = { logs.lines.append($0) } }
    return c
}

final class LogBox { var lines: [String] = [] }

private func folder(of store: HelperStateStore) -> String { (store.path as NSString).deletingLastPathComponent }

/// The charger was switched off by one helper run; the next one started while CHIE couldn't be read.
private func recordedOffThenUnreadableAtStart(_ smc: FakeSMC, _ store: HelperStateStore, logs: LogBox? = nil) throws -> SMCController {
    try ctl(smc, store).apply(AppliedState(adapterEnabled: false))
    #expect(smc.keys["CHIE"]!.bytes == [0x08])
    smc.unreadableKeys = ["CHIE"]
    let c = ctl(smc, store, logs: logs)
    #expect(c.probe.adapterControl == nil)
    return c
}

@Suite("Helper batch: rollback probes again before giving up")
struct RollbackReprobeTests {
    @Test func aKeyThatReadsAgainIsRestoredThroughTheFreshProbe() throws {
        let smc = FakeSMC.thisMac(); let store = batchStore()
        let c = try recordedOffThenUnreadableAtStart(smc, store)
        smc.unreadableKeys = []
        smc.writes = []
        let restored = c.rollBack(why: "test")
        #expect(restored.contains("adapter re-enabled (key found on a fresh probe)"))
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && !c.hasOutstandingChanges)
        #expect(smc.writes.allSatisfy { $0.key == "CHIE" && $0.bytes == [0x00] }, "this path only ever switches on")
    }

    @Test func aKeyStillUnreadableStaysOnRecordUntouched() throws {
        let smc = FakeSMC.thisMac(); let store = batchStore(); let logs = LogBox()
        let c = try recordedOffThenUnreadableAtStart(smc, store, logs: logs)
        smc.writes = []
        #expect(c.rollBack(why: "test").isEmpty)
        #expect(smc.writes.isEmpty && c.outstandingChanges == ["adapter"])
        #expect(logs.lines.contains { $0.contains("couldn't be read just now: left on record") })
    }

    @Test func aFreshlyFoundKeyThatWontSwitchOnStaysOnRecord() throws {
        let smc = FakeSMC.thisMac(); let store = batchStore(); let logs = LogBox()
        let c = try recordedOffThenUnreadableAtStart(smc, store, logs: logs)
        smc.unreadableKeys = []
        smc.failingKeys = ["CHIE"]
        #expect(!c.rollBack(why: "test").contains { $0.hasPrefix("adapter re-enabled") })
        #expect(c.outstandingChanges == ["adapter"] && smc.keys["CHIE"]!.bytes == [0x08])
        #expect(logs.lines.contains { $0.contains("found on a fresh probe but NOT restored") })
    }
}

@Suite("Helper batch: floor failures are logged, not silent")
struct FloorLoggingTests {
    @Test func failuresAreLoggedFirstThenEveryFiveMinutesAndRecoveryIsLogged() throws {
        let smc = FakeSMC.thisMac(); let store = batchStore(); let logs = LogBox()
        var level: Int? = 80
        let c = ctl(smc, store, battery: { level }, logs: logs)
        try c.apply(AppliedState(adapterEnabled: false))
        level = 5
        smc.failingKeys = ["CHIE"]
        let t = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<20 { #expect(!c.enforceFloor(now: t + Double(i) * 15)) }   // 0…285 s
        #expect(logs.lines.filter { $0.contains("could NOT be re-enabled") }.count == 1)
        #expect(!c.enforceFloor(now: t + 300))
        #expect(logs.lines.filter { $0.contains("could NOT be re-enabled") }.count == 2)
        #expect(c.floorFailures == 21)
        smc.failingKeys = []
        #expect(c.enforceFloor(now: t + 315))
        #expect(logs.lines.contains("charger re-enabled at the floor after 21 failed tries"))
        #expect(c.floorFailures == 0 && c.current.adapterEnabled)
    }
}

@Suite("Helper batch: an unreadable charger key is reported")
struct UnreadableChargerKeyTests {
    @Test func anUnreadableChargerKeyIsReportedAndBlocksAPlainReset() {
        let smc = FakeSMC.thisMac(); let store = batchStore()
        let c = ctl(smc, store)
        smc.failRead = { $0 == "CHIE" }
        let found = c.unrecordedChanges()
        #expect(found.count == 1 && found[0].hasPrefix("CHIE couldn't be read"))
        #expect(HelperExit.reset(outstanding: [], unrecorded: !found.isEmpty) == 4)
        #expect(smc.writes.isEmpty)
    }

    /// E4: unreadable at start-up, the key looks like "no charger control": still reported.
    @Test func aChargerKeyUnreadableAtStartUpIsReportedNotTakenAsAbsent() {
        let smc = FakeSMC.thisMac(); let store = batchStore()
        smc.unreadableKeys = ["CHIE"]
        let outcome = HardwareProber.examine(smc: smc)
        #expect(outcome.probe.adapterControl == nil && outcome.unreadable["CHIE"] != nil)
        let c = SMCController(smc: smc, probe: outcome.probe, policy: WritePolicy(adapterControl: true), policyNote: "test",
                              store: store, batteryPercent: { 80 }, probeUnreadable: outcome.unreadable)
        smc.unreadableKeys = []
        let found = c.unrecordedChanges()
        #expect(found.count == 1 && found[0].hasPrefix("CHIE couldn't be read when the helper started"))
        #expect(HelperExit.reset(outstanding: [], unrecorded: true) == 4)
        #expect(smc.writes.isEmpty)
        // A Mac that truly has no charger key says nothing.
        let plain = SMCController(smc: smc, probe: HardwareProbe(smcAvailable: true), policy: .disabled, policyNote: "test",
                                  store: batchStore(), batteryPercent: { 80 })
        #expect(plain.unrecordedChanges().isEmpty)
    }
}

@Suite("Helper batch: a record is said to be cleared only once it's saved")
struct RecordSavedTests {
    @Test func confirmRestoredSaysWhenTheRecordCouldNotBeSaved() throws {
        let smc = FakeSMC.thisMac(); let store = batchStore()
        let c = ctl(smc, store)
        try c.recordForVerification("adapter")
        let dir = folder(of: store)
        chmod(dir, 0o555)
        defer { chmod(dir, 0o755) }
        #expect(!c.confirmRestored("adapter"))
        #expect(c.outstandingChanges == ["adapter"])
        chmod(dir, 0o755)
        #expect(c.confirmRestored("adapter") && c.outstandingChanges.isEmpty)
    }

    @Test func aMissingKeysRecordIsSaidClearedOnlyOnceSaved() throws {
        let smc = FakeSMC.thisMac(); let store = batchStore(); let logs = LogBox()
        try store.save(HelperState(dirty: ["inhibit"]))   // this Mac has no charge-inhibit key
        let c = ctl(smc, store, logs: logs)
        let dir = folder(of: store)
        chmod(dir, 0o555)
        defer { chmod(dir, 0o755) }
        #expect(!c.rollBack(why: "test").contains("inhibit: no such key on this Mac, record cleared"))
        #expect(logs.lines.contains { $0.contains("inhibit: no such key on this Mac, but the record couldn't be saved") })
        #expect(c.outstandingChanges == ["inhibit"])
        chmod(dir, 0o755)
        #expect(c.rollBack(why: "test").contains("inhibit: no such key on this Mac, record cleared"))
        #expect(c.outstandingChanges.isEmpty)
    }

    @Test func theCorruptCopyIsMentionedOnlyWhenItExists() throws {
        let smc = FakeSMC.thisMac(); let store = batchStore()
        let dir = folder(of: store)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: URL(fileURLWithPath: store.path))
        let c = ctl(smc, store)
        chmod(dir, 0o555)   // nothing can be saved, so no copy can be made either
        defer { chmod(dir, 0o755) }
        let restored = c.rollBack(why: "test")
        #expect(restored.contains { $0.hasPrefix("rollback record unreadable (no copy of it could be kept)") })
        #expect(!FileManager.default.fileExists(atPath: store.corruptCopyPath))
    }
}

@Suite("Helper log: a repeating failure doesn't fill it")
struct RepeatLimiterTests {
    @Test func identicalLinesAreHeldBackThenCounted() {
        var r = RepeatLimiter()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(r.admit("adapter NOT re-enabled", now: t) == "adapter NOT re-enabled")
        for i in 1...19 { #expect(r.admit("adapter NOT re-enabled", now: t + Double(i) * 15) == nil) }
        #expect(r.admit("something else", now: t + 290) == "something else", "different lines are never held")
        #expect(r.admit("adapter NOT re-enabled", now: t + 300) == "adapter NOT re-enabled (repeated 19 more times since it was last logged)")
        #expect(r.admit("adapter NOT re-enabled", now: t + 315) == nil)
    }

    @Test func aClockThatStepsBackDoesNotSilenceALine() {
        var r = RepeatLimiter()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        _ = r.admit("x", now: t)
        #expect(r.admit("x", now: t - 60) == "x")
    }

    /// A rollback that keeps failing on every watchdog tick logs once per 5 minutes, not every 15 s.
    @Test func aRollbackThatKeepsFailingLogsRarely() {
        let smc = FakeSMC.thisMac(); let store = batchStore(); let logs = LogBox()
        let c = ctl(smc, store, logs: logs)
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        c.clock = { now }
        _ = try? c.apply(AppliedState(adapterEnabled: false))
        smc.failingKeys = ["CHIE"]
        for _ in 0...20 { _ = c.rollBack(why: "tick"); now += 15 }   // 0 to 300 s
        let failures = logs.lines.filter { $0.hasPrefix("adapter NOT re-enabled") }
        #expect(failures.count == 2, "\(failures)")
        #expect(failures.last?.contains("repeated 19 more times") == true)
        smc.failingKeys = []
        _ = c.rollBack(why: "tick")
        #expect(c.current.adapterEnabled)
    }

    /// `holdOnDisconnect` is an instruction: a state that differs only there is already in place.
    @Test func holdOnDisconnectIsNotAHardwareDifference() {
        let a = AppliedState(allowCharging: true, adapterEnabled: true, led: .system, holdOnDisconnect: true)
        #expect(a != .safeDefault && a.sameHardware(as: .safeDefault))
        #expect(!AppliedState(adapterEnabled: false).sameHardware(as: .safeDefault))
        #expect(!AppliedState(allowCharging: false).sameHardware(as: .safeDefault))
    }
}

@Suite("Build IDs")
struct BuildIDTests {
    /// The helper reports the ID of its own code, which is what the app compares with.
    @Test func theHelperReportsItsOwnCodesID() {
        #expect(HelperResponse(ok: true).helperBuild == BuildInfo.helperSource)
        #expect(BuildInfo.helperShort.count == min(12, BuildInfo.helperSource.count))
    }
}
