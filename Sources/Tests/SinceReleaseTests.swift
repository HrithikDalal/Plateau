import Foundation
import Testing

@Suite("Faults found by comparing with 0.3.0")
@MainActor
struct SinceReleaseTests {
    /// The second copy never starts, but its init loads the saved state.
    @Test func aCopyThatNeverStartsHasNoTimer() {
        let store = MemoryStateStore()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-since-\(UUID().uuidString)")
        let first = PausingMac()
        first.model.persist()
        store.values = (first.storage.defaults as! MemoryStateStore).values
        // No hooks: exactly what AppDelegate.init makes. Never started, and its timer is stopped before it can fire.
        let second = AppModel(launchMode: .normal, persist: true, hooks: nil, storage: .init(defaults: store, historyDirectory: dir))
        let timer = Mirror(reflecting: second).children.first { $0.label == "_timer" || $0.label == "timer" }?.value as? Timer
        #expect(timer == nil, "a copy that only shows an alert must not tick")
        timer?.invalidate()
    }

    /// The last calibration step, with replies that take a moment.
    @Test func calibrationLastStepNotices() {
        let m = PausingMac(limit: 80, percent: 98)
        m.mac.replyDelay = 0.2
        m.model.startCalibration()
        m.model.controller.calibration?.phase = .rechargeToFull
        m.run(30); m.reach(99); m.run(90)
        m.mac.level.percent = 100; m.mac.charging = false; m.mac.amperageMA = 0; m.run(10)
        m.mac.level.percent = 95; m.mac.amperageMA = -2000; m.run(300)
        #expect(m.mac.chargerOff)
        let notices = m.model.notices
        m.gate.losesReply = { _ in true }
        for _ in 0..<12 where m.model.helper == .connected { m.run(5) }
        m.run(5)
        m.gate.losesReply = nil
        #expect(!notices.contains { $0.contains("once the charger is connected") }, "Plateau has it switched off")
        #expect(m.model.controller.lastCalibrationCompleted == nil, "still at 95%, the limit is 80%")
    }

    /// The first reply after launch is lost.
    @Test func firstReplyLostAtLaunch() {
        let m = PausingMac(limit: 80, percent: 60)
        m.model.addTask(ScheduledTask(action: .setChargeLimit(90), start: m.mac.now.addingTimeInterval(120), rule: .daily))
        m.model.shutdown()
        m.mac.now += 300
        m.mac.helperDown = true
        m.relaunch()
        m.run(5)
        m.mac.helperDown = false
        m.run(60)
        #expect(m.prefs.values.limit == 90)
    }

    /// A limit refused just after the simulator was opened.
    @Test func refusedLimitWhileInTheSimulator() {
        let m = PausingMac(limit: 80, percent: 60)
        m.run(30)
        m.mac.replyDelay = 1
        m.prefs.failWrites = true
        m.model.setLimit(90)
        m.model.simulation = true
        m.run(10)
        m.model.simulation = false
        m.run(30)
        #expect(m.model.settings.chargeLimit == 80)
    }

    /// Flying east at 05:00 with a daily 07:00 task: the Mac was awake and Plateau was running all along.
    @Test func flyingEastSaysTheTimeZoneChanged() {
        let zone = Box(TimeZone(identifier: "Europe/London")!)
        let m = PausingMac(limit: 80, percent: 60)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone.value
        m.mac.now = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 4))!
        var h = m.hooks
        h.timeZone = { zone.value }
        m.model = AppModel(launchMode: .normal, persist: true, hooks: h, storage: m.storage)
        m.model.start()
        m.model.addTask(ScheduledTask(action: .setChargeLimit(90), start: cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 7))!, rule: .daily))
        m.run(3600)
        zone.value = TimeZone(identifier: "Asia/Kolkata")!
        m.run(60)
        #expect(m.model.taskLog.map(\.outcome) == ["Missed (Mac asleep, app not running or time zone changed)"])
    }
}
