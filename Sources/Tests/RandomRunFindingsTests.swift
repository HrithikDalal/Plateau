import Foundation
import Testing

@Suite("Faults found by long random runs")
@MainActor
struct RandomRunFindingsTests {
    /// macOS's limit is off, as on a new Mac, and the battery is charging above the limit just chosen.
    @Test func aFirstLimitUnderTheChargeIsOnItsWayNotImpossible() {
        let m = PausingMac(limit: 80, percent: 72), model = m.model
        m.prefs.values = MCLValues(featureState: 2, limit: 80); m.prefs.reported = nil
        m.run(70)
        #expect(model.limitSwitchedOff && model.isEnforced)
        model.setLimit(60)
        for _ in 0..<14 {
            m.run(5)
            #expect(model.isEnforced)
            #expect(!model.notices.contains { $0.hasPrefix("Nothing pauses charging") })
        }
        m.reach(73); m.run(60)
        #expect(model.limitInForce == 60 && model.isEnforced && model.notices.isEmpty)
    }

    /// macOS says nothing about its limit without the charger. Once the charger is back, that's over.
    @Test(arguments: [true, false]) func theOnBatteryNoticeGoesWithTheBattery(discharge: Bool) {
        let m = PausingMac(limit: 80, percent: 70), model = m.model
        m.prefs.onCharger = { [unowned m] in m.mac.cablePluggedIn && !m.mac.chargerOff }
        if discharge { #expect(model.startDischarge(to: 60) == nil) } else { m.mac.cablePluggedIn = false }
        m.mac.charging = false; m.mac.amperageMA = -2000
        m.run(130)
        #expect(model.notices.contains { $0.contains("on battery right now") })
        if discharge { model.stopDischarge() } else { m.mac.cablePluggedIn = true }
        m.mac.charging = true; m.mac.amperageMA = 3000
        var stale = 0
        for _ in 0..<16 { m.run(5); if model.notices.contains(where: { $0.contains("on battery right now") }) { stale += 5 } }
        #expect(stale <= 5)
    }

    /// The same chosen on battery, where macOS says nothing until the charger is back.
    @Test func aFirstLimitSetOnBatteryIsntCalledNotEnforced() {
        let m = PausingMac(limit: 80, percent: 72), model = m.model
        m.prefs.values = MCLValues(featureState: 2, limit: 80); m.prefs.reported = nil
        m.run(70)
        m.prefs.onCharger = { [unowned m] in m.mac.cablePluggedIn }
        m.mac.cablePluggedIn = false; m.mac.charging = false; m.mac.amperageMA = -2000
        m.run(70)
        model.setLimit(60)
        m.run(120)
        #expect(model.isEnforced && model.statusTitle == "On battery")
    }

    /// Set in Plateau on battery, then again in System Settings: only the later one is waited for.
    @Test func aLimitChosenAgainInSystemSettingsIsntMissed() {
        let m = PausingMac(limit: 80, percent: 70), model = m.model
        m.prefs.onCharger = { [unowned m] in m.mac.cablePluggedIn }
        m.mac.cablePluggedIn = false; m.mac.charging = false; m.mac.amperageMA = -2000
        m.run(70)
        model.setLimit(85); m.run(600)
        m.prefs.values = MCLValues(featureState: 1, limit: 90); m.prefs.notifyChanged()
        m.run(600)
        m.mac.cablePluggedIn = true; m.mac.charging = true; m.mac.amperageMA = 3000
        m.run(20); m.reach(71); m.run(200)
        #expect(model.lastActionMessage == nil && model.limitInForce == 90)
    }

    /// Charging above a limit just lowered, the battery warm, and a Top up starts.
    @Test func aHeatPauseOfATopUpAboveTheLimitHoldsTheCharge() {
        let m = PausingMac(limit: 95, percent: 90), model = m.model
        model.setLimit(80); m.run(10)
        m.makeHot()
        #expect(model.startTopUp() == nil)
        m.run(30)
        #expect(model.controller.heatHoldAt == 91)
        #expect(m.prefs.values.limit == 91)
        m.charge(1500)
        #expect(m.mac.level.percent! >= 90, "it doesn't run down to 80% on the charger")
        m.mac.temperatureC = 30; m.charge(2400)
        #expect(m.mac.level.percent! == 100, "the Top up goes on")
        model.stopTopUp(); m.run(30)
        #expect(m.prefs.values.limit == 80)
    }

    /// Switched on in System Settings a percent under the limit: macOS stops there before Plateau reads it again.
    @Test func aLimitSwitchedOnInSystemSettingsIsntCalledImpossible() {
        let m = PausingMac(limit: 80, percent: 78), model = m.model
        m.prefs.values = MCLValues(featureState: 2, limit: 80); m.prefs.reported = nil
        m.run(70)
        m.prefs.values = MCLValues(featureState: 1, limit: 80); m.prefs.notifyChanged()
        m.run(20); m.reach(80)
        for _ in 0..<14 {
            m.run(5)
            #expect(model.isEnforced && model.notices.isEmpty)
        }
        #expect(model.statusTitle == "Holding at limit")
    }

    /// Chosen in Plateau just as the helper stops answering, then again in System Settings: the later one stays.
    @Test func aLaterChoiceInSystemSettingsWinsWhileTheHelperIsAway() {
        let m = PausingMac(limit: 85, percent: 70), model = m.model
        #expect(model.startTopUp() == nil)
        m.reach(71); m.run(120)
        m.mac.helperDown = true
        model.setLimit(80)
        m.run(3600)
        m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged()
        m.run(300)
        m.mac.helperDown = false
        m.run(120)
        #expect(m.prefs.values.limit == 95 && !model.controller.topUpActive)
        #expect(model.lastActionMessage == "The charge limit was changed to 95% outside Plateau, so the Top up ended and your earlier 80% wasn't put back.")
    }

    /// Changed in System Settings while the simulator is on; a missed task pauses at that very limit on leaving it.
    @Test func aLimitChangedDuringTheSimulatorStaysAfterAPause() {
        let m = PausingMac(limit: 95, percent: 77), model = m.model
        m.run(70)
        model.simulation = true
        model.addTask(ScheduledTask(action: .pauseCharging, start: m.mac.now.addingTimeInterval(60), rule: .daily))
        m.run(1800)
        model.catchUpMissed = true
        m.prefs.values = MCLValues(featureState: 1, limit: 90); m.prefs.notifyChanged(); m.prefs.reported = 90
        m.mac.level.percent = 90; m.mac.charging = false; m.mac.amperageMA = 0
        m.run(60)
        m.gate.holds = { _ in true }       // the helper answers a moment after the task has run
        model.simulation = false
        m.gate.holds = nil; m.gate.release()
        m.run(30)
        model.stopPause()
        m.run(120)
        #expect(m.prefs.writes.isEmpty && m.prefs.values.limit == 90)
    }

    /// A Top up paused at 61%, then Plateau quits, opens again and the Mac sleeps, all while the helper is away.
    @Test(arguments: [true, false]) func yourLimitSurvivesAHelperThatIsAwayAtQuitAndAtSleep(refused: Bool) {
        let m = PausingMac(limit: 95, percent: 60)
        #expect(m.model.startTopUp() == nil)
        m.reach(61); m.run(120)
        #expect(m.model.startPause() == nil)
        m.run(5)
        #expect(m.prefs.values.limit == 62)
        if refused { m.mac.helperDown = true } else { m.gate.holds = { _ in true } }
        m.model.shutdown()
        m.gate.held = []
        m.relaunch(); m.run(30)
        m.model.systemWillSleep()
        m.model.systemDidWake()
        m.gate.held = []; m.gate.holds = nil; m.mac.helperDown = false
        m.run(120)
        m.model.stopTopUp()
        m.run(120)
        #expect(m.prefs.values.limit == 95)
    }

    /// The pause of a Top up was asked for and the helper never answered: quitting mustn't forget what may be there.
    @Test(arguments: [true, false]) func aPauseNeverAnsweredDoesntCostYourLimitAtQuit(simulator: Bool) {
        let m = PausingMac(limit: 95, percent: 60)
        #expect(m.model.startTopUp() == nil)
        m.reach(61); m.run(120)
        m.gate.losesReply = { _ in true }
        m.gate.holds = { $0.command == .setMacOSLimit }
        #expect(m.model.startPause() == nil)
        m.gate.failFirst()
        if simulator { m.model.simulation = true; m.run(60) } else { m.model.shutdown() }
        while !m.gate.held.isEmpty { m.gate.failFirst() }
        m.gate.holds = nil; m.gate.losesReply = nil
        if !simulator { m.relaunch() }
        m.run(120)
        m.model.simulation = false
        m.model.stopTopUp()
        m.run(120)
        #expect(m.prefs.values.limit == 95)
    }

    /// Changed in System Settings while the simulator is on; a missed task sets the earlier limit on leaving it.
    @Test func aScheduledLimitIsSetAlsoRightAfterTheSimulator() {
        let m = PausingMac(limit: 80, percent: 70), model = m.model
        m.run(70)
        model.simulation = true
        model.catchUpMissed = true
        model.addTask(ScheduledTask(action: .setChargeLimit(80), start: m.mac.now.addingTimeInterval(60), rule: .daily))
        m.run(600)
        m.prefs.values = MCLValues(featureState: 1, limit: 90); m.prefs.notifyChanged(); m.prefs.reported = 90
        m.run(60)
        m.gate.holds = { _ in true }
        model.simulation = false
        m.gate.holds = nil; m.gate.release()
        m.run(60)
        #expect(model.taskLog.first?.outcome == "Done")
        #expect(m.prefs.values.limit == 80)
    }
}
