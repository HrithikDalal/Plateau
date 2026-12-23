import Foundation
import Testing
import Darwin

private func tempStore(lockTimeout: TimeInterval = 2) -> HelperStateStore {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-record-\(UUID().uuidString)").path
    var s = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
    s.lockTimeout = lockTimeout
    return s
}

private func controller(_ smc: FakeSMC, _ store: HelperStateStore, policy: WritePolicy = WritePolicy(adapterControl: true),
                        battery: Int? = 80) -> SMCController {
    SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: policy, policyNote: "test",
                  store: store, batteryPercent: { battery })
}

/// A2: a charger restore counts only once CHIE reads back "on", and until then the record and
/// `current` both say the charger is still off, so every safeguard keeps retrying.
@Suite("Rollback: a restore counts only once it reads back")
struct RollbackReadBackTests {
    @Test func aRestoreThatThrowsStaysRecordedAndOff() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore()
        let ctl = controller(smc, store)
        try ctl.apply(AppliedState(adapterEnabled: false))
        smc.failingKeys = ["CHIE"]
        #expect(!ctl.rollBack(why: "test").contains("adapter re-enabled"))
        #expect(ctl.hasOutstandingChanges && !ctl.current.adapterEnabled)
    }

    @Test func aRestoreTheSMCSilentlyIgnoresStaysRecordedAndOff() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore()
        let ctl = controller(smc, store)
        try ctl.apply(AppliedState(adapterEnabled: false))
        smc.ignoreWrite = { key, bytes in key == "CHIE" && bytes == [0x00] }
        #expect(!ctl.rollBack(why: "test").contains("adapter re-enabled"), "no 'success' without the read-back")
        #expect(ctl.hasOutstandingChanges && !ctl.current.adapterEnabled)
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
    }

    @Test func aRestoreThatCantBeReadBackStaysRecordedAndOff() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore()
        let ctl = controller(smc, store)
        try ctl.apply(AppliedState(adapterEnabled: false))
        smc.failRead = { $0 == "CHIE" }
        #expect(!ctl.rollBack(why: "test").contains("adapter re-enabled"))
        #expect(ctl.hasOutstandingChanges && !ctl.current.adapterEnabled)
        smc.failRead = { _ in false }
        #expect(ctl.rollBack(why: "retry") == ["adapter re-enabled"])
        #expect(!ctl.hasOutstandingChanges && ctl.current.adapterEnabled)
    }

    @Test func anOffWriteThatDoesntTakeThrowsAndStaysRecorded() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore()
        let ctl = controller(smc, store)
        smc.ignoreWrite = { key, bytes in key == "CHIE" && bytes == [0x08] }
        #expect(throws: HelperError.notConfirmed("CHIE", [0x00])) { try ctl.apply(AppliedState(adapterEnabled: false)) }
        #expect(ctl.hasOutstandingChanges, "recorded before the write, kept until a restore reads back")
    }

    /// A fresh daemon or `--reset` process starts from the record, not from "all default".
    @Test func aNewProcessTakesItsStateFromTheRecord() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore()
        try controller(smc, store).apply(AppliedState(adapterEnabled: false))
        smc.ignoreWrite = { key, bytes in key == "CHIE" && bytes == [0x00] }
        let fresh = controller(smc, store)
        #expect(!fresh.current.adapterEnabled)
        let svc = HelperService(controller: fresh, now: Date())
        let r = svc.process(HelperRequest(command: .reset), now: Date())
        #expect(!r.ok && r.error?.hasPrefix("Reset incomplete") == true, "the app is told, not sent an ok")
        #expect(r.applied?.adapterEnabled == false)
    }

    @Test func sleepAndTheFloorRetryAFailedRestore() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore()
        var level = 40
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: WritePolicy(adapterControl: true),
                                policyNote: "", store: store, batteryPercent: { level })
        try ctl.apply(AppliedState(adapterEnabled: false))
        smc.failingKeys = ["CHIE"]
        ctl.rollBack(why: "test")
        smc.failingKeys = []
        level = 5
        #expect(ctl.enforceFloor(), "the floor still sees the charger off and acts")
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && !ctl.hasOutstandingChanges)

        try ctl.apply(AppliedState(adapterEnabled: true))
        level = 40
        try ctl.apply(AppliedState(adapterEnabled: false))
        smc.failingKeys = ["CHIE"]
        ctl.rollBack(why: "test")
        smc.failingKeys = []
        ctl.prepareForSleep()
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && !ctl.hasOutstandingChanges)
    }

    @Test func theHeartbeatFallbackRetriesAFailedRestore() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore()
        let ctl = controller(smc, store)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let svc = HelperService(controller: ctl, now: t0)
        #expect(svc.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)), now: t0).ok)
        smc.failingKeys = ["CHIE"]
        svc.watchdogTick(now: t0.addingTimeInterval(HelperIPC.heartbeatTimeout + 1))
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        smc.failingKeys = []
        svc.watchdogTick(now: t0.addingTimeInterval(HelperIPC.heartbeatTimeout + 16))
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && !ctl.hasOutstandingChanges, "the next tick tries again")
    }
}

/// A3: several processes share the record; none may save over another's entry.
@Suite("Rollback record: shared between processes")
struct RollbackRecordSharingTests {
    @Test func twoProcessesKeepEachOthersEntries() throws {
        let smc = FakeSMC(keys: ["CHIE": ("hex_", [0x00]), "CHTE": ("ui32", [0, 0, 0, 0])]); let store = tempStore()
        let daemon = controller(smc, store, policy: WritePolicy(chargeInhibit: true))
        let verify = controller(smc, store)
        try verify.recordForVerification(.adapter)              // --verify-adapter, about to switch off
        try daemon.apply(AppliedState(allowCharging: false))    // the daemon, from its own copy
        #expect(store.load().0.dirty == ["adapter", "inhibit"], "the verify run's entry survives the daemon's save")
    }

    @Test func aLockHeldElsewhereBlocksTheWriteNotTheRestore() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore(lockTimeout: 0.2)
        let ctl = controller(smc, store)
        try ctl.apply(AppliedState(adapterEnabled: false))
        let fd = open(store.lockPath, O_RDWR)
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        defer { flock(fd, LOCK_UN); close(fd) }
        smc.writes = []
        ctl.rollBack(why: "while locked")
        #expect(smc.keys["CHIE"]!.bytes == [0x00], "the charger comes back on even without the record lock")
        #expect(ctl.hasOutstandingChanges, "the record can't be cleared yet, so it stays listed (the safe direction)")
    }

    @Test func noSwitchOffWhileTheRecordIsLocked() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore(lockTimeout: 0.2)
        try store.save(HelperState())
        let fd = LockFile.open(store.lockPath)
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        defer { flock(fd, LOCK_UN); close(fd) }
        let ctl = controller(smc, store)
        #expect(throws: HelperError.self) { try ctl.apply(AppliedState(adapterEnabled: false)) }
        #expect(smc.writes.isEmpty, "no switch-off without recording it first")
    }

    /// Security audit H1: a lock any account can open, it can also hold (flock works on a read-only
    /// descriptor), which would stop the daemon starting or freeze the record. The locks live in a
    /// folder only root can enter, under new names (a descriptor open on an old file still works).
    @Test func theLocksLiveInAFolderOnlyItsOwnerCanEnter() throws {
        let store = tempStore()
        let dir = (store.path as NSString).deletingLastPathComponent
        try store.update { _ in }
        #expect(store.lockPath == dir + "/locks/helper-state.lock")
        func mode(_ p: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: p)[.posixPermissions]) as? Int) ?? -1 }
        #expect(mode(dir + "/locks") == 0o700)
        #expect(mode(store.lockPath) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: store.path + ".lock"), "not the old, world-readable name")
        #expect(ServiceLock.path == "/Library/Application Support/Plateau/locks/helper-running.lock")
        let running = dir + "/locks/running.lock"
        try? FileManager.default.removeItem(atPath: dir + "/locks")
        if let fd = ServiceLock.tryHold(path: running) { ServiceLock.release(fd) } else { Issue.record("not held") }
        #expect(mode(dir + "/locks") == 0o700 && mode(running) == 0o600)
    }

    @Test func theServiceLockAllowsOneHolder() throws {
        let path = tempStore().path + ".running"
        guard let first = ServiceLock.tryHold(path: path) else { Issue.record("couldn't take the lock"); return }
        #expect(ServiceLock.tryHold(path: path) == nil, "a second holder (a check beside the daemon) is refused")
        ServiceLock.release(first)
        let again = ServiceLock.tryHold(path: path)
        #expect(again != nil)
        if let again { ServiceLock.release(again) }
    }
}

/// The update: helpers from before the `locks` folder take both locks under their old names, beside the
/// record, and know nothing of `locks/`. The one still installed while this build's commands run by hand,
/// and an older copy run by hand beside this build's daemon, must still be seen. Neither old file is ever
/// created here, and the daemon itself never looks at the old service lock (security audit H1).
@Suite("Rollback record and service lock: beside an older helper")
struct OlderHelperLockTests {
    private func folder() -> String {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-older-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    /// As an older helper takes its lock: beside the record, created 0644, held.
    private func holdOldLock(_ path: String) -> Int32 {
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        #expect(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0)
        return fd
    }

    /// `--verify-*` or `--reset` from this build while the older helper is still installed and running.
    @Test func aCommandCountsAnOlderHelperAsRunning() {
        let dir = folder()
        let old = holdOldLock(dir + "/helper-running.lock")
        defer { flock(old, LOCK_UN); close(old) }
        let (attempt, oldFD) = ServiceLock.attemptBesideOlderHelper(path: dir + "/locks/helper-running.lock",
                                                                    oldPath: dir + "/helper-running.lock")
        #expect(attempt == .busy && oldFD == nil)
        guard case .held(let fd) = ServiceLock.attempt(path: dir + "/locks/helper-running.lock") else {
            Issue.record("the new lock was left held"); return
        }
        ServiceLock.release(fd)
    }

    /// With the older helper stopped, the command holds the old name too, so that helper can't start
    /// in the middle of it (it refuses to start while its lock is held).
    @Test func aCommandHoldsTheOldNameSoAnOlderHelperCantStartMidway() {
        let dir = folder()
        close(open(dir + "/helper-running.lock", O_RDWR | O_CREAT, 0o644))      // left by the stopped helper
        let (attempt, oldFD) = ServiceLock.attemptBesideOlderHelper(path: dir + "/locks/helper-running.lock",
                                                                    oldPath: dir + "/helper-running.lock")
        guard case .held(let fd) = attempt, let oldFD else { Issue.record("\(attempt), old \(String(describing: oldFD))"); return }
        defer { ServiceLock.release(fd); ServiceLock.release(oldFD) }
        let olderStart = open(dir + "/helper-running.lock", O_RDWR | O_CLOEXEC)
        defer { close(olderStart) }
        #expect(flock(olderStart, LOCK_EX | LOCK_NB) != 0, "the older helper would find its lock held")
    }

    /// Where no older helper ever ran, nothing is made under the old name. And the daemon's own start
    /// never looks at it: anyone can hold a descriptor on that world-readable file (H1).
    @Test func theOldNameIsNeverCreatedAndNeverStopsTheDaemon() {
        let dir = folder()
        let (attempt, oldFD) = ServiceLock.attemptBesideOlderHelper(path: dir + "/locks/helper-running.lock",
                                                                    oldPath: dir + "/helper-running.lock")
        if case .held(let fd) = attempt { ServiceLock.release(fd) } else { Issue.record("\(attempt)") }
        #expect(oldFD == nil && !FileManager.default.fileExists(atPath: dir + "/helper-running.lock"))
        let held = holdOldLock(dir + "/helper-running.lock")       // someone holds the old name
        defer { flock(held, LOCK_UN); close(held) }
        guard case .held(let fd) = ServiceLock.attempt(path: dir + "/locks/helper-running.lock") else {
            Issue.record("the daemon would not start"); return
        }
        ServiceLock.release(fd)
    }

    /// An older build's process in the middle of its read-change-save (its lock held under the old
    /// name) while this build's daemon records a switch-off: the new entry isn't recorded, so the
    /// switch-off isn't made, and the older build's save can't drop it.
    @Test func anOlderBuildMidChangeHoldsBackANewEntry() throws {
        let dir = folder()
        var store = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
        store.oldLockTimeout = 0.1
        try store.save(HelperState())
        let old = holdOldLock(store.path + ".lock")
        var stale = store.read().state                                   // the older build has read the record
        let smc = FakeSMC.thisMac()
        let ctl = controller(smc, store)
        #expect(throws: HelperError.self) { try ctl.apply(AppliedState(adapterEnabled: false)) }
        #expect(smc.writes.isEmpty && smc.keys["CHIE"]!.bytes == [0x00], "no switch-off without its entry")
        stale.dirty.insert(.macOSLimit)                                  // the older build saves its change
        try store.save(stale)
        flock(old, LOCK_UN); close(old)
        #expect(store.read().state.dirty == ["macoslimit"])
        try ctl.apply(AppliedState(adapterEnabled: false))               // its lock let go: recorded, then made
        #expect(store.read().state.dirty == ["adapter", "macoslimit"] && smc.keys["CHIE"]!.bytes == [0x08])
    }

    /// An older build that finishes its change within the wait: this build waits for it, then reads
    /// the record afresh, so both entries are kept.
    @Test func anOlderBuildThatFinishesInTimeKeepsBothEntries() throws {
        let dir = folder()
        var waiting = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
        waiting.oldLockTimeout = 3                                       // well past the older build's 0.1 s
        let store = waiting
        try store.save(HelperState())
        let old = holdOldLock(store.path + ".lock")
        let stale = store.read().state
        let released = DispatchSemaphore(value: 0)
        Thread {
            Thread.sleep(forTimeInterval: 0.1)
            var s = stale
            s.dirty.insert(.macOSLimit)
            try? store.save(s)
            flock(old, LOCK_UN); close(old)
            released.signal()
        }.start()
        try store.update { $0.dirty.insert(.adapter) }
        released.wait()
        #expect(store.read().state.dirty == ["adapter", "macoslimit"])
    }

    /// Clearing is never held back by an older build's lock (H1: anyone may hold that file): the
    /// charger comes back on and its entry goes.
    @Test func anOlderBuildsLockNeverHoldsBackAClear() throws {
        let dir = folder()
        var store = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
        store.oldLockTimeout = 0.1
        let smc = FakeSMC.thisMac()
        let ctl = controller(smc, store)
        try ctl.apply(AppliedState(adapterEnabled: false))
        let old = holdOldLock(store.path + ".lock")
        defer { flock(old, LOCK_UN); close(old) }
        ctl.rollBack(why: "test")
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && !ctl.hasOutstandingChanges && store.read().state.dirty.isEmpty)
    }
}

/// B4: records from other versions, and unreadable ones.
@Suite("Rollback record: upgrades and damage")
struct RollbackRecordVersionTests {
    private func write(_ json: String, to store: HelperStateStore) throws {
        try FileManager.default.createDirectory(atPath: (store.path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: URL(fileURLWithPath: store.path))
    }

    @Test func aRecordWithAnUnknownFieldOrNoSchemaStillLoads() throws {
        let store = tempStore()
        try write(#"{"dirty":["adapter"],"somethingNewer":{"x":1}}"#, to: store)
        let r = store.read()
        #expect(!r.unreadable && r.state.dirty == ["adapter"])
    }

    @Test func aRecordFromANewerSchemaKeepsItsListButNotItsValues() throws {
        let store = tempStore()
        try write(#"{"schema":99,"dirty":["fan","macoslimit"],"macOSLimitOriginal":{"featureState":1,"limit":80}}"#, to: store)
        let r = store.read()
        #expect(r.state.dirty == ["fan", "macoslimit"] && !r.trusted)
        #expect(r.state.macOSLimitOriginal == nil, "values written back only from a record this helper understands")
    }

    @Test func anUnreadableRecordIsKeptAsACopyAndReported() throws {
        let smc = FakeSMC.thisMac(); let store = tempStore()
        try write("garbage", to: store)
        let ctl = controller(smc, store)
        #expect(ctl.recordWasUnreadable && !ctl.current.adapterEnabled, "taken to mean the charger may be off")
        let restored = ctl.rollBack(why: "manual --reset", includingMacOSLimit: true)
        #expect(restored.contains { $0.hasPrefix("rollback record unreadable (a copy is kept at") })
        #expect(String(data: FileManager.default.contents(atPath: store.corruptCopyPath) ?? Data(), encoding: .utf8) == "garbage")
        #expect(!ctl.hasOutstandingChanges && smc.keys["CHIE"]!.bytes == [0x00])
    }
}

@Suite("Helper: pmset with a time limit")
struct TimedProcessTests {
    @Test func exitStatusIsReturned() throws {
        #expect(try TimedProcess.run("/usr/bin/true", [], timeout: 2) == 0)
        #expect(try TimedProcess.run("/usr/bin/false", [], timeout: 2) == 1)
    }

    @Test func aStuckProgramIsStoppedAtTheLimit() {
        let started = Date()
        #expect(throws: TimedProcess.Failure.self) { try TimedProcess.run("/bin/sleep", ["30"], timeout: 0.3) }
        #expect(Date().timeIntervalSince(started) < 2, "stopped, not waited for")
    }

    @Test func theDaemonsPmsetLimitIsUnderTheAppsSocketTimeout() {
        #expect(HelperDaemonLimits.pmsetTimeout < Double(HelperDaemonLimits.clientTimeout))
    }

    @Test func energyModeIsDecidedInTwoHalves() {
        let smc = FakeSMC.thisMac(); let store = tempStore()
        let off = HelperService(controller: controller(smc, store, policy: .disabled), now: Date())
        #expect(off.energyModeGate(HelperRequest(command: .setEnergyMode, energyMode: .low), uid: nil, now: Date())
                == .refuse(HelperService.energyModeDisabled))
        let on = HelperService(controller: controller(smc, store, policy: WritePolicy(powerMode: true)), now: Date())
        #expect(on.energyModeGate(HelperRequest(command: .setEnergyMode, energyMode: .low, energyModeSource: .charger), uid: nil, now: Date()) == .run(.low, .charger))
        #expect(on.energyModeGate(HelperRequest(command: .setEnergyMode, energyMode: .low), uid: nil, now: Date()) == .refuse("Missing power source"))
        #expect(on.pmsetReply(.success(0)).ok)
        let timedOut = on.pmsetReply(.failure(TimedProcess.Failure.timedOut("/usr/bin/pmset", 1.5)))
        #expect(!timedOut.ok && timedOut.error == "pmset didn't finish within 1.5 s and was stopped")
    }
}
