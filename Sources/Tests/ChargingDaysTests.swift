import Foundation
import Testing

/// Whole days of use where two features meet: the battery ends where the person expects and the limit stays theirs.
@Suite("Charging: tasks at launch, the simulator, calibration's last step, a limit switched off")
@MainActor
struct ChargingDaysTests {
    /// Launch with replies that take a moment, as the real asynchronous helper does.
    private func relaunchWithLateReply(_ m: PausingMac) {
        m.mac.replyDelay = 0.2
        m.relaunch()
    }

    /// Tasks due at launch.
    @Test func aTaskDueWhenPlateauOpensReachesTheHelper() {
        let m = PausingMac(limit: 80, percent: 60)
        m.model.addTask(ScheduledTask(action: .setChargeLimit(90), start: m.mac.now.addingTimeInterval(120), rule: .daily))
        m.model.shutdown()
        m.mac.now += 300
        relaunchWithLateReply(m)
        m.run(60)
        #expect(m.prefs.values.limit == 90)
    }
    @Test func aMissedTopUpRunsWhenPlateauOpens() {
        let m = PausingMac(limit: 80, percent: 60)
        m.model.catchUpMissed = true
        m.model.addTask(ScheduledTask(action: .topUp, start: m.mac.now.addingTimeInterval(3600), rule: .daily))
        m.model.shutdown()
        m.mac.now += 3 * 3600
        relaunchWithLateReply(m)
        m.run(60)
        #expect(m.model.controller.topUpActive)
    }

    /// Order of missed tasks.
    @Test func missedLimitsAreCaughtUpInTheOrderTheyWereDue() {
        let m = PausingMac(limit: 80, percent: 60)
        m.model.catchUpMissed = true
        let now = m.mac.now
        // Added in this order: the morning's 80%, then the evening's 100%.
        m.model.addTask(ScheduledTask(action: .setChargeLimit(80), start: now.addingTimeInterval(10 * 3600), rule: .daily))
        m.model.addTask(ScheduledTask(action: .setChargeLimit(100), start: now.addingTimeInterval(1 * 3600), rule: .daily))
        m.model.systemWillSleep()
        m.mac.now += 11 * 3600
        m.model.systemDidWake()
        m.run(60)
        #expect(m.prefs.values.limit == 80, "the later task's limit is the one that should stand")
        #expect(m.model.taskLog.count == 2)
    }
    /// Starting a Top up runs a tick, and with it the schedule, before the next task's turn.
    @Test func eachMissedTaskRunsOnce() {
        let m = PausingMac(limit: 80, percent: 60)
        m.model.catchUpMissed = true
        let now = m.mac.now
        m.model.addTask(ScheduledTask(action: .pauseCharging, start: now.addingTimeInterval(7200), rule: .daily))
        m.model.addTask(ScheduledTask(action: .topUp, start: now.addingTimeInterval(3600), rule: .daily))
        m.model.systemWillSleep(); m.mac.now += 3 * 3600; m.model.systemDidWake()
        m.run(30)
        #expect(m.model.taskLog.map(\.action) == [.pauseCharging, .topUp], "\(m.model.taskLog.map(\.outcome))")
        #expect(m.model.controller.topUpActive && m.model.controller.pausedAt != nil)
    }

    /// Calibration's last step and one lost reply.
    @Test func aLostReplyDoesntEndCalibrationEarly() {
        let m = PausingMac(limit: 80, percent: 98)
        m.model.startCalibration()
        m.model.controller.calibration?.phase = .rechargeToFull
        m.run(30); m.reach(99); m.run(90)                                   // macOS reports the lifted 100%
        m.mac.level.percent = 100; m.mac.charging = false; m.mac.amperageMA = 0; m.run(10)
        m.mac.level.percent = 95; m.mac.amperageMA = -2000; m.run(30)
        #expect(m.mac.chargerOff && m.model.controller.calibration?.phase == .returnToLimit)
        m.gate.losesReply = { _ in true }
        for _ in 0..<12 where m.model.helper == .connected { m.run(5) }
        m.run(5)
        m.gate.losesReply = nil
        #expect(m.model.controller.lastCalibrationCompleted == nil, "still at 95%, the limit is 80%")
    }

    /// Sleep in calibration's last step.
    @Test func sleepInCalibrationsLastStepDoesntChargeBackTo100() {
        let m = PausingMac(limit: 80, percent: 98)
        m.model.startCalibration()
        m.model.controller.calibration?.phase = .rechargeToFull
        m.run(30); #expect(m.prefs.values.limit == 100, "lifted for the charge")
        m.mac.level.percent = 100; m.mac.charging = false; m.mac.amperageMA = 0; m.run(10)
        m.mac.level.percent = 85; m.mac.amperageMA = -2000; m.run(30)
        m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 80, "asleep on the charger, macOS charges to this")
    }

    /// Limit switched off, then on battery.
    @Test func aLimitSwitchedOffOnBatteryIsntShownAsOn() {
        let m = PausingMac(limit: 80, percent: 70)
        m.run(60)
        m.mac.cablePluggedIn = false; m.mac.charging = false; m.mac.amperageMA = -1000
        m.run(60)
        m.prefs.values = MCLValues(featureState: 0, limit: 80); m.prefs.notifyChanged()     // 100% in System Settings
        m.run(120)
        #expect(m.model.limitInForce == 100)
        m.model.setLimit(80); m.run(30)
        #expect(m.prefs.values == MCLValues(featureState: 1, limit: 80), "choosing 80% must switch it on again")
    }

    /// A switch tried in the simulator.
    @Test func automaticDischargeTriedInTheSimulatorDoesntDischargeTheRealBattery() {
        let m = PausingMac(limit: 80, percent: 95)
        m.mac.charging = false; m.mac.amperageMA = 0
        m.run(30)
        #expect(!m.mac.chargerOff)
        m.model.simulation = true
        m.model.settings.automaticDischarge = true
        m.model.tick()
        m.model.simulation = false
        m.run(30)
        #expect(!m.mac.chargerOff)
    }

    /// Leaving, and a relaunch into the simulator and out of it, bring the real battery's settings back.
    @Test func theRealSettingsOutliveARelaunchIntoTheSimulator() {
        let m = PausingMac(limit: 80, percent: 80)
        m.model.settings.heatProtectionEnabled = true
        m.model.simulation = true
        m.model.settings.automaticDischarge = true; m.model.settings.heatProtectionEnabled = false
        m.model.shutdown(); m.relaunch()
        #expect(m.model.simulation)
        m.model.settings.automaticDischarge = true
        m.model.simulation = false
        #expect(!m.model.settings.automaticDischarge && m.model.settings.heatProtectionEnabled)
    }

    /// A Top up ends when Plateau quits, also where there was no limit to lift.
    @Test func aTopUpWithTheLimitOffDoesntOutliveAQuit() {
        let m = PausingMac(limit: 80, percent: 70)
        m.prefs.values = MCLValues(featureState: 2, limit: 80); m.prefs.notifyChanged(); m.reach(71); m.run(120)
        #expect(m.model.limitInForce == 100, "macOS reports no limit")
        #expect(m.model.startTopUp() == nil)
        m.run(30); m.model.shutdown(); m.mac.now += 86400; m.relaunch(); m.run(30)
        m.model.setLimit(80); m.run(60)
        #expect(m.prefs.values == MCLValues(featureState: 1, limit: 80))
    }
}
