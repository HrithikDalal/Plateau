import Foundation
import Testing

/// Engineer E14: an unreadable record is read as "the charger may be changed". On a Mac whose charger key
/// exists but can't be read, that guess used to stay on record forever, so `--reset` exited 1 and
/// uninstalling stopped, with nothing anyone could restore. Now an explicit
/// `--reset` clears an entry that is only a guess, with no usable key on a fresh probe; the service keeps
/// it listed and retries (the key may read again, and the guess may be true); a real entry always stays.
@Suite("Rollback record: a guess from an unreadable record doesn't stay forever")
struct AssumedRecordTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-e14-\(UUID().uuidString)").path
    var path: String { dir + "/helper-state.json" }
    func store(root: Bool = false) -> HelperStateStore { HelperStateStore(path: path, requireRootOwner: root) }

    /// CHIE present, switched off, but unreadable (as bf keys can be).
    func mac() -> FakeSMC {
        let smc = FakeSMC(keys: ["CHIE": ("hex_", [0x08])])
        smc.unreadableKeys = ["CHIE"]
        return smc
    }

    func controller(_ smc: FakeSMC, store: HelperStateStore? = nil) -> SMCController {
        SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: WritePolicy(adapterControl: true),
                      policyNote: "", store: store ?? self.store(), batteryPercent: { 80 })
    }

    func corruptRecord() throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: URL(fileURLWithPath: path))
    }

    /// The record is rewritten as readable at its first change, so "came from an unreadable record" must
    /// be kept in the file: here a change is made before any rollback, and the guess is cleared by the
    /// next process (a restart).
    @Test func theGuessIsRememberedAcrossARewriteAndARestart() throws {
        try corruptRecord()
        let smc = mac()
        // A supervised check of macOS's limit records its change (a real entry) and is stopped.
        try controller(smc).recordForVerification(.macOSLimit)
        let onDisk = store().read()
        #expect(!onDisk.unreadable && onDisk.state.dirty == ["adapter", "macoslimit"])
        #expect(onDisk.state.assumed == ["adapter"], "macOS's limit was really recorded; the charger is still a guess")
        let restarted = controller(smc)
        restarted.rollBack(why: "startup")
        #expect(restarted.outstandingChanges == ["adapter", "macoslimit"], "the service keeps a guess listed")
        let reset = controller(smc)
        reset.rollBack(why: "manual --reset", clearingGuesses: true)
        #expect(reset.outstandingChanges == ["macoslimit"], "the guess goes; the real entry stays")
    }

    /// The service (start-up, watchdog, floor, sleep) never clears a guess: the charger may really have
    /// been left off before the record was damaged, and its key may read again a moment later. A guessed
    /// charger entry stays listed while CHIE can't be read and is restored once it reads.
    @Test func theServiceKeepsAGuessedChargerEntryAndRestoresItWhenTheKeyReads() throws {
        try corruptRecord()
        let smc = mac()
        let ctl = controller(smc)
        ctl.rollBack(why: "startup")
        #expect(ctl.outstandingChanges.contains("adapter"), "still listed, so it is retried")
        #expect(!ctl.current.adapterEnabled, "still counted as off")
        smc.unreadableKeys = []
        ctl.rollBack(why: "watchdog")
        #expect(smc.keys["CHIE"]!.bytes == [0x00], "the charger is back on")
        #expect(!ctl.outstandingChanges.contains("adapter") && ctl.current.adapterEnabled)
    }

    /// When --reset clears a guessed charger entry because CHIE can't be read, it must not report
    /// success: it exits 4 (charger state unknown), so the uninstaller stops instead of removing the
    /// helper with the charger possibly off and nothing on record.
    @Test func aResetThatClearsAGuessedChargerEntryExitsFourNotZero() throws {
        try corruptRecord()
        let smc = mac()
        // Built as SMCController.live() builds it: the start-up probe's unreadable keys are kept.
        let outcome = HardwareProber.examine(smc: smc)
        let ctl = SMCController(smc: smc, probe: outcome.probe, policy: WritePolicy(adapterControl: true),
                                policyNote: "", store: store(), batteryPercent: { 80 }, probeUnreadable: outcome.unreadable)
        let restored = ctl.rollBack(why: "manual --reset", includingMacOSLimit: true, clearingGuesses: true)
        #expect(restored.contains { $0.hasPrefix("adapter: listed only because the record was unreadable") })
        #expect(ctl.outstandingChanges.isEmpty)
        let unrecorded = ctl.unrecordedChanges()
        #expect(unrecorded.contains { $0.hasPrefix("CHIE couldn't be read") })
        #expect(HelperExit.reset(outstanding: ctl.outstandingChanges, unrecorded: !unrecorded.isEmpty) == 4)
    }

    /// Clearing a guess is only for an entry whose key can't be found: an explicit --reset with the key
    /// readable restores through it.
    @Test func anExplicitResetStillRestoresAGuessWhoseKeyReads() throws {
        try corruptRecord()
        let smc = FakeSMC(keys: ["CHIE": ("hex_", [0x08])])
        let ctl = controller(smc)
        ctl.rollBack(why: "manual --reset", clearingGuesses: true)
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        #expect(ctl.outstandingChanges.isEmpty)
    }

    /// Fail safe: a change Plateau really recorded stays listed while its key can't be read, as before.
    @Test func aRealEntryStaysWhileItsKeyCantBeRead() throws {
        let smc = FakeSMC(keys: ["CHIE": ("hex_", [0x00])])
        try controller(smc).apply(AppliedState(adapterEnabled: false))
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        smc.unreadableKeys = ["CHIE"]
        let restarted = controller(smc)
        restarted.rollBack(why: "manual --reset", clearingGuesses: true)
        #expect(restarted.outstandingChanges == ["adapter"], "a real change is never cleared without a restore")
        smc.unreadableKeys = []
        restarted.rollBack(why: "retry")
        #expect(restarted.outstandingChanges.isEmpty && smc.keys["CHIE"]!.bytes == [0x00])
    }

    /// A record that isn't trusted (not root-owned, or writable by others) can't mark an entry as a guess.
    @Test func anUntrustedRecordCantMarkAnEntryAsAGuess() throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data(#"{"schema":1,"dirty":["adapter"],"assumed":["adapter"]}"#.utf8).write(to: URL(fileURLWithPath: path))
        let untrusted = store(root: true)
        #expect(!untrusted.read().trusted && untrusted.read().state.assumed.isEmpty)
        let ctl = controller(mac(), store: untrusted)
        ctl.rollBack(why: "manual --reset", clearingGuesses: true)
        #expect(ctl.outstandingChanges == ["adapter"])
    }

    @Test func theFieldIsWrittenOnlyWhenThereIsAGuess() throws {
        let s = store()
        try s.save(HelperState(dirty: ["macoslimit", "adapter"], assumed: ["adapter"]))
        #expect(RollbackRecordGoldenTests.canonical(try Data(contentsOf: URL(fileURLWithPath: path)))
                == #"{"assumed":["adapter"],"dirty":["adapter","macoslimit"],"schema":1}"#)
        try s.save(HelperState(dirty: ["macoslimit"]))
        #expect(!String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self).contains("assumed"))
        // A guess is dropped once its entry goes, or once a real write records it.
        try s.save(HelperState(dirty: ["adapter", "macoslimit"], assumed: ["adapter", "macoslimit"]))
        try s.update { $0.dirty.remove("macoslimit") }
        #expect(s.read().state.assumed == ["adapter"])
    }
}
