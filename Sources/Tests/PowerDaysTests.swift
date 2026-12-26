import Foundation
import Testing

/// A Mac whose battery, limit and charger follow each other over hours, awake and asleep, with the
/// notifications Plateau posts.
@MainActor
final class LongDay {
    let m: PausingMac
    let port = FakeNotificationPort()
    var secondsPerPercent: TimeInterval = 60
    private var since: TimeInterval = 0

    init(limit: Int = 80, percent: Int = 60, policy: WritePolicy = WritePolicy(adapterControl: true, macOSChargeLimit: true)) {
        m = PausingMac(limit: limit, percent: percent, policy: policy)
        relaunch()
        m.run(10)
    }
    var model: AppModel { m.model }
    var mac: FakeMac { m.mac }
    var percent: Int { mac.level.percent ?? 0 }
    var posted: [String] { port.posted.map { "\($0.title): \($0.body)" } }

    func relaunch() {
        var h = m.hooks
        h.notifier = port
        m.model = AppModel(launchMode: .normal, persist: true, hooks: h, storage: m.storage)
        m.model.start()
    }

    func physics(_ step: TimeInterval) {
        let plugged = mac.cablePluggedIn && !mac.chargerOff
        since += step
        while since >= secondsPerPercent {
            since -= secondsPerPercent
            let p = percent, limit = m.prefs.reported ?? 100
            if !plugged || p > limit { mac.level.percent = max(5, p - 1) } else if p < limit { mac.level.percent = min(100, p + 1) }
            m.prefs.registerPending()
        }
        let on = plugged && percent < (m.prefs.reported ?? 100)
        if mac.charging && !on { m.prefs.registerPending() }
        mac.charging = on
        mac.amperageMA = !plugged ? -2000 : on ? 3000 : 0
    }

    func awake(_ seconds: TimeInterval, _ each: (() -> Void)? = nil) {
        mac.run(seconds, model: model) { [self] in physics(5); each?() }
    }
    /// The app hears about the sleep, then nothing runs but the battery.
    func asleep(_ seconds: TimeInterval) {
        mac.service.systemWillSleep(now: mac.now)
        model.systemWillSleep()
        for _ in 0..<Int(seconds / 5) { mac.now += 5; physics(5) }
        mac.service.systemHasPoweredOn()
        model.systemDidWake()
    }
}

@Suite("Power features over real days")
@MainActor
struct PowerDaysTests {
    private let phase: (LongDay) -> CalibrationRun.Phase? = { $0.model.controller.calibration?.phase }

    // MARK: Calibration

    /// Lid closed in the first discharge step: with macOS's limit still lifted the battery charged to 100%
    /// and sat there all night.
    @Test func asleepInADischargeStepTheBatteryStopsAtTheLimit() {
        let d = LongDay(percent: 90)
        d.model.startCalibration()
        d.awake(5400)
        #expect(phase(d) == .dischargeToLow && d.percent < 30)
        d.asleep(8 * 3600)
        #expect(d.percent == 80)
        d.awake(8 * 3600)
        #expect(phase(d) == nil && d.percent == 80 && d.m.prefs.values.limit == 80)
        #expect(d.port.posted.map(\.kind) == [.calibrationDone], "it goes on after wake, to the end")
    }

    @Test func unpluggedInAChargeStepItSaysToPlugIn() {
        let d = LongDay(percent: 60)
        d.model.startCalibration()
        d.awake(300)
        d.mac.cablePluggedIn = false
        d.awake(60)
        #expect(d.model.reasonLineUnderGauge?.contains("plug in to continue") == true)
        #expect(!d.model.statusIsActive, "nothing is happening until then")
    }

    /// Unplugged for the night isn't "no progress": back on the charger it keeps the Mac awake and says nothing.
    @Test func hoursUnpluggedAreNotAStall() {
        let d = LongDay(percent: 60)
        d.model.startCalibration()
        d.awake(300)
        d.mac.cablePluggedIn = false
        d.awake(60)
        d.secondsPerPercent = 1200
        d.asleep(6 * 3600)
        d.mac.cablePluggedIn = true
        d.awake(60)
        #expect(d.model.controller.calibration?.isStalled(now: d.mac.now) == false)
        #expect(d.model.requested.preventSleep)
    }

    @Test func aRelaunchTheNextDayIsNotAStall() {
        let d = LongDay(percent: 60)
        d.model.startCalibration()
        d.awake(300)
        d.model.persist()
        d.mac.now += 20 * 3600
        d.relaunch()
        d.awake(10)
        #expect(phase(d) == .chargeToFull)
        #expect(d.model.controller.calibration?.isStalled(now: d.mac.now) == false)
    }

    @Test func aSlowChargeIsNotAStall() {
        let d = LongDay(percent: 60)
        d.secondsPerPercent = 420
        d.model.startCalibration()
        d.awake(4.2 * 3600)
        #expect(phase(d) == .chargeToFull && d.percent > 90)
        #expect(d.model.controller.calibration?.isStalled(now: d.mac.now) == false)
        #expect(d.model.requested.preventSleep)
    }

    /// Stopped short of 100% it still is one, also with the gauge moving a point up and down, and sleep
    /// doesn't start the four hours again.
    @Test func aBatteryThatStopsRisingIsAStall() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ p: Int) -> BatterySnapshot { BatterySnapshot(timestamp: t0, percent: p, isPluggedIn: true, isCharging: false) }
        var run = CalibrationRun(startedAt: t0)
        for h in 0..<5 { _ = run.step(at(h % 2 == 0 ? 80 : 79), limit: 80, now: t0 + Double(h) * 3600) }
        #expect(run.isStalled(now: t0 + 4.5 * 3600))
        run.resume(after: t0 + 4.5 * 3600)
        #expect(run.isStalled(now: t0 + 9 * 3600))
    }

    /// The helper goes quiet as the second charge completes: the lifted limit (100%) isn't yours.
    @Test func aLostReplyDoesntFinishTheCalibrationEarly() {
        let d = LongDay(percent: 97)
        d.model.settings.calibrationLowPercent = 90
        d.model.startCalibration()
        var lost = false
        d.m.gate.losesReply = { _ in lost }
        for _ in 0..<1200 where phase(d) != .returnToLimit && phase(d) != nil {
            if phase(d) == .rechargeToFull && d.percent >= 99 { lost = true }
            d.awake(5)
        }
        #expect(lost && phase(d) == .returnToLimit && d.percent == 100)
        #expect(!d.port.posted.contains { $0.kind == .calibrationDone })
        lost = false
        d.awake(3600)
        #expect(phase(d) == nil && d.percent == 80)
        #expect(d.port.posted.filter { $0.kind == .calibrationDone }.count == 1)
    }

    /// With macOS's limit off, calibration needs only the charger switch (README), and still has to keep the
    /// Mac awake while it charges.
    @Test func withoutTheLimitsCheckItKeepsTheMacAwakeToo() {
        let d = LongDay(percent: 60, policy: WritePolicy(adapterControl: true))
        d.m.prefs.values = MCLValues(featureState: 2, limit: 80); d.m.prefs.reported = nil
        d.awake(60)
        #expect(!d.model.mayKeepAwake)
        d.model.startCalibration()
        d.awake(60)
        #expect(phase(d) == .chargeToFull && !d.model.canUse(.chargeLimit))
        #expect(d.model.mayKeepAwake)
    }

    // MARK: Heat

    @Test func tooWarmIsPostedOnceChargingHasReallyStopped() {
        let d = LongDay(percent: 60)
        d.m.makeHot()
        d.mac.run(5, model: d.model)
        #expect(d.mac.charging && d.model.pauseOnItsWay && d.posted.isEmpty)
        d.awake(600)
        #expect(!d.mac.charging && d.port.posted.map(\.kind) == [.tooWarm])
    }

    @Test func tooWarmIsNotPostedWhenTheChargerCouldntBeSwitchedOff() {
        let d = LongDay(percent: 40)
        d.mac.smc.failWrite = { k, b in k == "CHIE" && b != [0] }
        d.m.makeHot()
        d.awake(60)
        #expect(d.mac.charging && d.posted.isEmpty)
        d.mac.smc.failWrite = { _, _ in false }
        d.awake(120)
        #expect(d.mac.chargerOff && d.port.posted.map(\.kind) == [.tooWarm])
    }

    /// On the charger switch the pause comes back every ten minutes while the battery stays hot: one spell,
    /// one notification, until it has cooled.
    @Test func aHotDayIsPostedOnce() {
        let d = LongDay(percent: 40)
        d.secondsPerPercent = 150
        d.m.makeHot()
        d.awake(6 * 3600)
        #expect(d.port.posted.map(\.kind) == [.tooWarm])
        d.mac.temperatureC = 30
        d.awake(1800)
        d.mac.level.percent = 40
        d.m.makeHot()
        d.awake(1800)
        #expect(d.port.posted.map(\.kind) == [.tooWarm, .tooWarm], "cooled, then hot again")
    }

    // MARK: Low Power rules

    /// Plugged in before the helper's answer to the low-battery rule arrives, or after an answer that never
    /// came: its Low Power is still put back.
    @Test(arguments: [(1.0, 0.5), (3.0, 10.0)])
    func pluggedInBeforeTheAnswerTheLowRuleIsStillPutBack(delay: TimeInterval, plugAfter: TimeInterval) async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let model = mac.launch { h in
            h.readEnergyModes = { [unowned mac] in EnergyModeReading(battery: mac.energyMode[.battery], charger: mac.energyMode[.charger]) }
        }
        mac.cablePluggedIn = false
        mac.level.percent = 21
        var rules = LowPowerRules(); rules.enabled = true
        model.lowPowerRules = rules
        mac.run(70, model: model); await drainMain()
        mac.replyDelay = delay
        mac.level.percent = 20
        mac.run(0.5, every: 0.5, model: model); await drainMain()
        #expect(mac.energyMode[.battery] == .low)
        mac.replyDelay = 0
        for _ in 0..<Int(plugAfter / 0.5) - 1 { mac.run(0.5, every: 0.5, model: model); await drainMain() }
        mac.cablePluggedIn = true
        for _ in 0..<6 { mac.run(0.5, every: 0.5, model: model); await drainMain() }
        for _ in 0..<60 { mac.run(5, model: model); await drainMain() }
        #expect(mac.energyMode[.battery] == .automatic, "\(mac.energyModeCalls)")
    }

    /// Both rule sets through a day, with a mode chosen by hand in System Settings.
    @Test func bothRuleSetsThroughADay() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]; mac.adapterWatts = 96; mac.temperatureC = 32
        let model = mac.launch { h in
            h.readEnergyModes = { [unowned mac] in EnergyModeReading(battery: mac.energyMode[.battery], charger: mac.energyMode[.charger]) }
        }
        var low = LowPowerRules(); low.enabled = true; model.lowPowerRules = low
        var high = EnergyModeRules(); high.enabled = true; model.energyModeRules = high
        func expect(_ battery: EnergyMode, _ charger: EnergyMode, _ what: Comment) async {
            for _ in 0..<40 { mac.run(5, model: model); await drainMain() }
            #expect(mac.energyMode == [.battery: battery, .charger: charger], what)
        }
        await expect(.automatic, .automatic, "the first reading changes nothing")
        mac.cablePluggedIn = false; await expect(.automatic, .automatic, "unplugged")
        mac.cablePluggedIn = true; await expect(.automatic, .high, "plugged in")
        mac.temperatureC = 41; await expect(.automatic, .automatic, "too warm")
        mac.temperatureC = 39; await expect(.automatic, .automatic, "not cool enough yet")
        mac.temperatureC = 37; await expect(.automatic, .high, "cooled")
        mac.energyMode[.charger] = .low; await expect(.automatic, .low, "chosen by hand: stays")
        mac.cablePluggedIn = false; mac.level.percent = 19; await expect(.low, .low, "low battery")
        mac.energyMode[.battery] = .automatic; await expect(.automatic, .low, "switched off by hand: stays")
        mac.cablePluggedIn = true; await expect(.automatic, .high, "plugged in again")
        mac.cablePluggedIn = false; mac.level.percent = 18; await expect(.low, .high, "low battery again")
        mac.cablePluggedIn = true; await expect(.automatic, .high, "put back")
    }

    // MARK: The simulator

    @Test func aPretendHotBatteryDoesntSwitchTheRealChargerOff() {
        let d = LongDay(percent: 60)
        d.model.settings.heatProtectionEnabled = true
        d.model.sim = SimulatedBattery(charge: 40, pluggedIn: true, temperatureC: 45)
        d.model.sim.ambientC = 45
        d.model.simulation = true
        d.mac.run(5, model: d.model)
        #expect(d.model.requested.mode == .heatPaused && !d.model.requested.adapterEnabled)
        d.model.simulation = false
        d.mac.run(10, model: d.model)
        #expect(!d.mac.chargerOff && d.model.requested.mode == .charging)
    }

    @Test(arguments: [true, false]) func aPretendCalibrationIsNotTheRealBatterysLast(relaunched: Bool) {
        let d = LongDay(percent: 60)
        d.model.sim = SimulatedBattery(charge: 95, pluggedIn: true)
        d.model.simulation = true
        d.model.simSpeed = 600
        d.model.startCalibration()
        for _ in 0..<2000 where d.model.controller.calibration != nil { d.mac.run(5, model: d.model) }
        #expect(d.model.controller.lastCalibrationCompleted != nil)
        if relaunched { d.relaunch() }     // still in the simulator
        #expect(d.model.simulation)
        d.model.simulation = false
        d.mac.run(10, model: d.model)
        #expect(d.model.controller.lastCalibrationCompleted == nil)
    }

    // MARK: Notifications once, and only when true

    @Test func aTopUpIsDoneOnce() {
        let d = LongDay(percent: 95)
        d.model.startTopUp()
        d.awake(1800)
        for _ in 0..<3 {
            d.mac.level.percent = 99; d.mac.charging = true; d.mac.amperageMA = 800
            d.mac.run(60, model: d.model)
            d.awake(3600)
        }
        #expect(d.port.posted.map(\.kind) == [.topUpDone])
    }

    @Test func restingAPointUnderTheLimitIsNotReachingItAgain() {
        let d = LongDay(percent: 75)
        d.model.notificationSettings.set(.limitReached, on: true)
        d.awake(1800)
        for _ in 0..<3 {
            d.mac.level.percent = 79; d.mac.charging = false; d.mac.amperageMA = 0
            d.mac.run(3600, model: d.model)
            d.mac.level.percent = 80
            d.mac.run(3600, model: d.model)
        }
        #expect(d.port.posted.map(\.kind) == [.limitReached])
    }

    /// Plateau's timer can fire before macOS says "did wake": the hours asleep still aren't hours without
    /// the helper.
    @Test func aBlipAsTheMacSleepsIsNotLostContactOnWake() {
        let d = LongDay(percent: 80)
        d.mac.helperDown = true
        d.mac.run(40, model: d.model)
        d.model.systemWillSleep()
        d.mac.now += 8 * 3600
        d.model.tick()
        d.mac.helperDown = false
        d.model.systemDidWake()
        d.mac.run(60, model: d.model)
        #expect(d.posted.isEmpty)
    }

    /// The discharge was stopped, and said so, when the battery couldn't be read.
    @Test func aDischargeStoppedUnreadIsNotDone() {
        let d = LongDay(percent: 80)
        d.model.startDischarge(to: 77)
        d.mac.run(20, model: d.model)
        #expect(d.model.requested.mode == .discharging)
        d.mac.batteryUnreadable = true
        d.mac.run(60, model: d.model)
        d.mac.batteryUnreadable = false
        d.mac.level.percent = 76
        d.mac.run(30, model: d.model)
        #expect(!d.port.posted.contains { $0.kind == .dischargeDone })
    }
}
