import Foundation
import Testing

/// The helper saves its record, writes macOS's limit, then settles the record. It can die at any of these
/// steps, also in a setup check: `--reset` still goes back to the limit that was yours, and never over a
/// later choice.
@Suite("macOS's limit: a helper that dies in the middle of a change")
struct InterruptedWriteTests {
    let prefs = FakeMacOSLimit(state: 1, limit: 80)
    let dir = tempDir()
    var file: URL { URL(fileURLWithPath: dir + "/helper-state.json") }

    func helper() -> SMCController {
        makeController(FakeSMC.thisMac(), policy: WritePolicy(macOSChargeLimit: true), level: BatteryLevel(), dir: dir, macOSLimit: prefs)
    }
    func on(_ limit: Int) -> MCLValues { MCLValues(featureState: 1, limit: limit) }

    /// Runs `body`, then puts the record on disk back to how it was at the last write to the preferences.
    func dyingAfterTheWrite(_ body: () throws -> Void) rethrows {
        var record: Data?
        prefs.beforeWrite = { record = try? Data(contentsOf: file) }
        try body()
        prefs.beforeWrite = nil
        try? record?.write(to: file)
    }
    /// The same, but the helper died just before that write: the preferences go back too.
    func dyingBeforeTheWrite(_ body: () throws -> Void) rethrows {
        let before = prefs.values
        try dyingAfterTheWrite(body)
        prefs.values = before
    }
    func restart() -> SMCController {
        let c = helper()
        c.rollBack(why: "startup")
        return c
    }
    func reset(_ c: SMCController) { c.rollBack(why: "manual --reset", includingMacOSLimit: true) }

    // MARK: A value Plateau replaced, chosen again later

    @Test func aLaterChoiceOfThatValueSurvivesReset() throws {
        let c = helper()
        try c.setMacOSLimit(100, onlyOver: 80)
        try dyingAfterTheWrite { try c.setMacOSLimit(80, onlyOver: 100) }
        let r = restart()
        prefs.values = on(100)      // days later, in System Settings
        reset(r)
        #expect(prefs.values == on(100))
    }

    @Test func aLaterChoiceOfThatValueIsWhatAPausePutsBack() throws {
        let c = helper()
        try c.setMacOSLimit(90)
        try dyingAfterTheWrite { try c.setMacOSLimit(85) }
        let r = restart()
        prefs.values = on(90)
        try r.setMacOSLimit(61, onlyOver: 90)
        reset(r)
        #expect(prefs.values == on(90))
    }

    /// No crash: the record couldn't be saved again after the write (its lock was held). The next tick does it.
    @Test func aRecordThatCouldntBeSettledIsSettledLater() throws {
        let c = helper()
        try c.setMacOSLimit(90)
        let lock = HelperStateStore(path: file.path, requireRootOwner: false).lockPath
        var fd: Int32 = -1
        prefs.beforeWrite = { fd = LockFile.open(lock); flock(fd, LOCK_EX) }
        try c.setMacOSLimit(85)
        prefs.beforeWrite = nil; flock(fd, LOCK_UN); close(fd)
        HelperService(controller: c, now: Date()).watchdogTick(now: Date())
        prefs.values = on(90)
        reset(c)
        #expect(prefs.values == on(90))
    }

    // MARK: A value Plateau was about to write, and never did

    /// Whoever sets that value later, it isn't Plateau.
    @Test(arguments: [false, true]) func aLaterChoiceOfAValueNeverWrittenSurvivesReset(firstChange: Bool) throws {
        let c = helper()
        if !firstChange { try c.setMacOSLimit(90) }
        try dyingBeforeTheWrite { try c.setMacOSLimit(100, onlyOver: firstChange ? 80 : 90) }
        let r = restart()
        prefs.values = on(100)
        reset(r)
        #expect(prefs.values == on(100))
    }

    /// Plateau's 90% was still in place when the helper died: it goes back to yours.
    @Test func aChangeNeverWrittenStillGoesBackToYourLimit() throws {
        let c = helper()
        try c.setMacOSLimit(90)
        try dyingBeforeTheWrite { try c.setMacOSLimit(61, onlyOver: 90) }
        reset(restart())
        #expect(prefs.values == on(80))
    }

    // MARK: A setup check cut short while Plateau holds a limit

    /// 80% is yours, 90% Plateau's. The check had put 90% back, and its record hadn't followed.
    @Test(arguments: [false, true]) func aCheckCutShortAfterItsPutBackKeepsYourLimit(thenAPause: Bool) throws {
        let c = helper()
        try c.setMacOSLimit(90)
        let hold = try #require(c.macOSLimitHold)
        try c.setCheckRestore(on(90))
        try c.setMacOSLimit(100, verifying: true)
        dyingAfterTheWrite { _ = c.putBackMacOSLimit(on(90), keeping: hold) }
        let r = restart()
        if thenAPause { try r.setMacOSLimit(61, onlyOver: 90) }
        reset(r)
        #expect(prefs.values == on(80))
    }

    /// 85% was chosen in System Settings after Plateau's 90%, and the check started from it.
    @Test func aCheckCutShortOverALaterChoiceKeepsThatChoice() throws {
        let c = helper()
        try c.setMacOSLimit(90)
        prefs.values = on(85)
        try c.setCheckRestore(on(85))
        try c.setMacOSLimit(95, verifying: true)
        let r = restart()
        #expect(prefs.values == on(85))
        reset(r)
        #expect(prefs.values == on(85))
    }

    /// 90% is yours, 80% Plateau's, and the check raises it to exactly 90%.
    @Test func aCheckThatRaisesToYourOwnLimitIsStillPutBack() throws {
        prefs.values = on(90)
        let c = helper()
        try c.setMacOSLimit(80)
        try c.setCheckRestore(on(80))
        try c.setMacOSLimit(90, verifying: true)
        let r = restart()
        #expect(prefs.values == on(80))
        reset(r)
        #expect(prefs.values == on(90))
    }
}
