import Foundation
import Testing

/// A pause, a Top up or heat protection while something else goes wrong: macOS's limit can't be read, a
/// request is refused, the helper is away, the clock changes. The limit still ends as the person's, heat
/// protection goes on, and what the screens say stays true.
@Suite("Pauses and Top up: when something goes wrong meanwhile")
@MainActor
struct PauseTroubleTests {
    private let limitOnly = WritePolicy(macOSChargeLimit: true)

    private func paused() -> PausingMac {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        return m
    }

    private func check(_ m: PausingMac, _ feature: SetupFeature?) {
        m.gate.checking = feature != nil
        m.mac.setupStatus = SetupStatus(running: feature.map { RunningCheck(feature: $0, startedAt: m.mac.now) })
    }

    // MARK: macOS's report can't be read

    @Test(arguments: [false, true]) func aPauseGoesOnWhileMacOSsReportCantBeRead(topUp: Bool) {
        let m = PausingMac()
        if topUp { m.model.startTopUp(); m.reach(61); m.run(60) }
        m.gate.pmsetFails = true
        m.model.startPause()
        let at = m.model.controller.pausedAt
        m.charge(5000)
        #expect(at != nil && m.model.controller.pausedAt == at && m.prefs.values.limit == at)
        m.gate.pmsetFails = false
        m.charge(300)
        #expect(m.model.controller.pausedAt == at && m.model.macOSHoldsPause)
    }

    /// The battery itself shows it then: it charges on past the pause.
    @Test(arguments: [false, true]) func aPauseTheBatteryChargesPastEndsWithoutMacOSsReport(heat: Bool) {
        let m = PausingMac(policy: limitOnly)
        if heat { m.makeHot(); m.run(10) } else { m.model.startPause() }
        m.reach(61); m.run(60)
        m.prefs.reported = nil; m.mac.charging = true; m.mac.amperageMA = 3000
        for p in 62...64 { m.mac.level.percent = p; m.run(150) }
        #expect(m.model.controller.pausedAt == nil && m.model.controller.heatHoldAt == nil)
        #expect(m.prefs.values.limit == 80)
    }

    // MARK: The simulator

    @Test(arguments: ["unreachable", "refuses", "no answer"]) func thePutBackIsRetriedInTheSimulator(how: String) {
        let m = paused()
        switch how {
        case "unreachable": m.mac.helperDown = true; m.run(1)
        case "refuses": m.prefs.failWrites = true
        default: m.gate.holds = { $0.command == .setMacOSLimit }
        }
        m.model.simulation = true
        m.run(5)
        #expect(m.prefs.values.limit == 61)
        #expect(m.model.notices.contains { $0.contains("80%") }, "said while it isn't back")
        m.mac.helperDown = false; m.prefs.failWrites = false; m.gate.holds = nil
        while !m.gate.held.isEmpty { m.gate.failFirst() }
        m.run(60)
        #expect(m.prefs.values.limit == 80 && m.model.controller.macOSLimitLiftedFrom == nil)
        #expect(!m.model.notices.contains { $0.contains("80%") })
    }

    @Test func aRelaunchIntoTheSimulatorPutsTheLimitBack() {
        let m = paused()
        m.prefs.failWrites = true; m.model.simulation = true; m.prefs.failWrites = false
        m.relaunch(); m.run(60)
        #expect(m.model.simulation && m.prefs.values.limit == 80)
    }

    /// Charge to Full Now had switched the limit off when the simulator was opened; should it come on again by itself, yours is put back.
    @Test(arguments: [false, true]) func aLimitSwitchedOnAgainIsPutBackFromTheSimulatorToo(quits: Bool) {
        let m = paused()
        m.prefs.values = MCLValues(featureState: 2, limit: 61); m.prefs.reported = nil; m.run(60)
        #expect(m.model.controller.pausedAt == nil && m.model.controller.macOSLimitLiftedFrom == 80)
        m.model.simulation = true; m.run(60)
        m.prefs.values = MCLValues(featureState: 1, limit: 61); m.prefs.reported = 61
        if quits { m.model.shutdown() } else { m.run(60) }
        #expect(m.prefs.values.limit == 80)
    }

    /// The simulator's Top up and pause are pretend, also as the real Mac goes to sleep.
    @Test(arguments: [false, true]) func theSimulatorsTasksDontReachTheRealLimitAtSleep(topUp: Bool) {
        let m = paused()
        m.prefs.failWrites = true; m.model.simulation = true
        if topUp { m.model.startTopUp() } else {
            m.model.sim = SimulatedBattery(charge: 70, pluggedIn: true); m.model.tick(); m.model.startPause()
        }
        m.prefs.failWrites = false
        m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 80)
    }

    // MARK: Heat protection after a refusal

    @Test func aRefusalDoesntSwitchHeatProtectionOff() {
        let m = PausingMac(percent: 55, policy: limitOnly)
        m.makeHot(); m.prefs.failWrites = true; m.run(10)
        #expect(m.model.lastActionMessage?.contains("wasn't paused") == true)
        m.prefs.failWrites = false
        m.charge(600)
        #expect(m.model.controller.heatHoldAt != nil && !m.mac.charging)
    }

    @Test func aSetupCheckDoesntSwitchHeatProtectionOff() {
        let m = PausingMac(percent: 55, policy: limitOnly)
        m.mac.setupStatus = SetupStatus(); m.run(35)
        check(m, .powerMode); m.makeHot(); m.run(60)
        check(m, nil)
        m.charge(600)
        #expect(m.model.controller.heatHoldAt != nil && !m.mac.charging)
    }

    /// Every request refused, for an hour: said once, not at each attempt.
    @Test func aHelperThatKeepsRefusingIsMentionedOnce() {
        let m = PausingMac(percent: 55, policy: limitOnly)
        m.makeHot(); m.prefs.failWrites = true; m.run(10)
        m.model.dismissActionMessage()
        m.charge(3600) { #expect(m.model.lastActionMessage == nil) }
    }

    /// With the charger switch, that stops the charge meanwhile, and the next pause tries the limit again.
    @Test func afterARefusalTheSwitchHelpsOutOnce() {
        let m = PausingMac(percent: 60)
        m.makeHot(); m.prefs.failWrites = true; m.run(10)
        #expect(m.mac.chargerOff)
        m.prefs.failWrites = false
        m.charge(900)
        #expect(!m.mac.chargerOff && m.model.controller.heatHoldAt != nil)
    }

    // MARK: Sleep

    /// Asleep at the heat pause's limit, the Top up couldn't charge all night.
    @Test(arguments: ["link error", "refused"]) func aTopUpPausedForHeatIsLiftedAgainBeforeSleep(how: String) {
        let m = PausingMac()
        m.model.startTopUp(); m.reach(61); m.run(30)
        m.makeHot(); m.run(10); m.reach(62); m.run(65)
        #expect(m.prefs.values.limit == 62)
        if how == "link error" {
            m.gate.losesReply = { _ in true }
            for _ in 0..<8 where m.model.canSetMacOSLimit { m.run(5) }
            m.gate.losesReply = nil
        } else {
            m.prefs.failWrites = true; m.mac.temperatureC = 30; m.run(330); m.prefs.failWrites = false
        }
        m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 100 && m.model.controller.topUpActive)
    }

    @Test func aTopUpsLiftThatTimedOutIsSentAgainBeforeSleep() {
        let m = PausingMac()
        m.model.startTopUp(); m.reach(61); m.run(30)
        m.makeHot(); m.run(10); m.reach(62); m.run(65)
        m.mac.temperatureC = 30; m.gate.holds = { $0.command == .setMacOSLimit }
        for _ in 0..<100 where m.gate.held.isEmpty { m.run(5) }
        #expect(!m.gate.held.isEmpty)
        while !m.gate.held.isEmpty { m.gate.failFirst() }
        m.gate.holds = nil
        m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 100)
    }

    @Test func aHeatPauseGoesBackBeforeSleepAlsoWhenTheBatteryCantBeRead() {
        let m = PausingMac(); m.makeHot(); m.run(10); m.reach(61); m.run(65)
        #expect(m.prefs.values.limit == 61)
        m.mac.batteryUnreadable = true
        m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 80 && m.model.controller.heatHoldAt == nil)
    }

    // MARK: The clock

    @Test func aClockSetBackDoesntHoldUpThePutBack() {
        let m = paused()
        m.prefs.failWrites = true; m.model.stopPause(); m.run(20)
        m.mac.now -= 3 * 3600; m.prefs.failWrites = false; m.run(60)
        #expect(m.prefs.values.limit == 80)
    }

    @Test(arguments: [-3.0, 2, 48]) func aClockChangeLeavesAPauseAlone(hours: Double) {
        let m = PausingMac()
        m.model.startPause(); m.run(20)
        m.mac.now += hours * 3600; m.run(60)
        #expect(m.model.controller.pausedAt == 61 && m.model.pauseTitle == "Charging pauses at 61%")
        m.reach(61); m.run(60)
        #expect(m.model.controller.pausedAt == 61 && m.model.pauseTitle == "Charging paused at 61%")
    }

    @Test func aClockSetBackDoesntHideANewLimit() {
        let m = PausingMac(limit: 90)
        m.model.setLimit(80); m.run(60)
        m.mac.now -= 3 * 3600; m.run(5); m.reach(61); m.run(60)
        #expect(m.model.limitInForce == 80)
    }

    // MARK: What is said, and when

    /// Reopened after a crash, mid-charge and too warm: the earlier pause's limit is still in the preferences,
    /// and macOS gets as long to take it as if it had been sent now.
    @Test func aHeatPauseOnALimitAlreadyThereGetsItsTimeToo() {
        let m = PausingMac()
        m.model.startPause(); m.run(20); m.makeHot(); m.run(5)
        m.prefs.failWrites = true
        m.relaunch(); m.run(60)
        #expect(m.model.controller.heatHoldAt == 61 && m.model.lastActionMessage == nil)
        m.reach(61); m.run(120)
        #expect(m.model.controller.heatHoldAt == 61 && m.model.lastActionMessage == nil && !m.mac.chargerOff)
    }

    @Test func aPausedTopUpMacOSChargesPastSaysSoAtOnce() {
        let m = PausingMac(percent: 85)
        m.mac.charging = false; m.mac.amperageMA = 0; m.run(5)
        m.model.startTopUp(); m.reach(86); m.run(30); m.model.startPause(); m.reach(87); m.run(60)
        for p in [88, 89] { m.mac.level.percent = p; m.mac.charging = true; m.mac.amperageMA = 3000; m.run(60) }
        #expect(m.model.controller.pausedAt == nil && m.model.controller.topUpActive)
        #expect(m.model.lastActionMessage == "Charging isn't paused: macOS didn't hold the limit at 87%. Your Top up goes on.")
        m.model.dismissActionMessage()
        for p in 90...100 { m.reach(p); m.run(120) }
        m.mac.cablePluggedIn = false; m.mac.charging = false; m.mac.amperageMA = -2000; m.run(60)
        #expect(m.model.lastActionMessage == nil && m.prefs.values.limit == 80)
    }

    @Test func aPauseThatHeldIsntBlamedForAnEarlierOne() {
        let m = paused()
        m.prefs.failWrites = true
        for p in [62, 63] { m.mac.level.percent = p; m.mac.charging = true; m.mac.amperageMA = 3000; m.run(60) }
        #expect(m.model.controller.pausedAt == nil)
        m.prefs.failWrites = false
        m.model.startPause(); m.run(10); m.reach(64); m.run(120)
        #expect(m.model.macOSHoldsPause)
        m.model.dismissActionMessage(); m.model.stopPause(); m.run(30)
        #expect(m.model.lastActionMessage == nil && m.prefs.values.limit == 80)
    }

    /// Your own number set again in System Settings, seen in macOS's report before the helper names it.
    @Test(arguments: [0.0, 5, 10, 15, 20, 25]) func yourLimitSetElsewhereIsntCalledNotHeld(after: Double) {
        let m = paused()
        m.run(after)
        m.prefs.values = MCLValues(featureState: 1, limit: 80); m.prefs.notifyChanged(); m.run(65)
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 80)
        #expect(m.model.lastActionMessage == "The charge limit was set back to 80% outside Plateau, so the pause ended.")
    }

    /// Seen on the owner's Mac on 2026-12-24: paused at 91% under 95%, then 85% chosen in System Settings.
    @Test func anotherLimitInSystemSettingsSaysThePauseEnded() {
        let m = paused()
        m.prefs.values = MCLValues(featureState: 1, limit: 85); m.prefs.notifyChanged(); m.run(65)
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 85)
        #expect(m.model.lastActionMessage == "The charge limit was changed to 85% outside Plateau, so the pause ended and your earlier 80% wasn't put back.")
    }

    @Test func anotherLimitDuringATopUpNamesTheTopUp() {
        let m = PausingMac(limit: 80, percent: 60)
        m.model.startTopUp(); m.reach(61); m.run(60)
        m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged(); m.run(65)
        #expect(!m.model.controller.topUpActive && m.prefs.values.limit == 95)
        #expect(m.model.lastActionMessage == "The charge limit was changed to 95% outside Plateau, so the Top up ended and your earlier 80% wasn't put back.")
    }

    @Test func aLimitChangedWithNothingRunningEndsNothing() {
        #expect(AppModel.changedWhileLiftedMessage(85, back: 95, ended: nil)
                == "The charge limit was changed to 85% outside Plateau, so your earlier 95% wasn't put back.")
        #expect(AppModel.changedWhileLiftedMessage(95, back: 95, ended: nil)
                == "The charge limit was set back to 95% outside Plateau, so Plateau left it there.")
        #expect(AppModel.changedWhileLiftedMessage(nil, back: 95, ended: "the calibration")
                == "The charge limit was switched off outside Plateau, so the calibration ended and your earlier 95% wasn't put back.")
    }

    /// Charge to Full Now, as seen on a Mac (macOS 27.3): macOS switches its limit off and doesn't switch it
    /// on again after the charge. Every screen says so, and setting a limit is the way back.
    @Test func chargeToFullNowSaysTheLimitIsOffAndHowToGetItBack() {
        let m = PausingMac(limit: 90)
        #expect(!m.model.limitSwitchedOff && m.model.limitSource == "macOS's own limit")
        m.model.startPause(); m.reach(61); m.run(60)
        m.prefs.values = MCLValues(featureState: 2, limit: 61); m.prefs.reported = nil; m.mac.charging = true; m.mac.amperageMA = 3000
        m.run(60)
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 61, "nothing is sent")
        #expect(m.model.lastActionMessage == "Charging isn't paused any more: macOS's Charge Limit was switched off, so it charges to 100%. Set your 90% limit again to get it back.",
                "short enough for the popover, which shows four lines")
        for percent in [70, 100] {
            m.mac.level.percent = percent; m.mac.charging = percent < 100; m.run(60)
            #expect(m.model.limitInForce == 100 && m.model.limitSwitchedOff && m.model.limitSource == "Off in macOS")
            #expect(m.model.reasonLine == "macOS's Charge Limit is off, so the battery charges to 100%")
        }
        // macOS's own report goes quiet on battery, and a relaunch starts without one: still off.
        m.mac.cablePluggedIn = false; m.mac.level.percent = 97; m.run(60)
        #expect(m.model.limitSwitchedOff && m.model.limitSource == "Off in macOS" && m.model.limitInForce == 100)
        m.relaunch(); m.run(10)
        #expect(m.model.limitSwitchedOff && m.model.limitSource == "Off in macOS" && m.model.limitInForce == 100)
        m.mac.cablePluggedIn = true; m.run(60)
        #expect(m.model.limitSwitchedOff && m.model.controller.macOSLimitLiftedFrom == 90)
        m.model.setLimit(90); m.run(60)
        #expect(m.prefs.values == MCLValues(featureState: 1, limit: 90))
        #expect(!m.model.limitSwitchedOff && m.model.limitSource == "macOS's own limit" && m.model.limitInForce == 90)
    }

    /// 100% chosen in Plateau is a limit that's on: not called off, and a Top up keeps its own words.
    @Test func aLimitOf100IsntCalledOff() {
        let m = PausingMac()
        m.model.setLimit(100); m.run(60)
        m.reach(61); m.run(60)      // macOS takes it at the next percent
        #expect(m.model.limitInForce == 100 && !m.model.limitSwitchedOff && m.model.limitSource == "macOS's own limit")
        m.prefs.values = MCLValues(featureState: 2, limit: 80); m.prefs.reported = nil; m.run(60)
        m.model.startTopUp(); m.run(10)
        #expect(m.model.controller.topUpActive && m.model.reasonLine == "Charging to 100% once, until you unplug")
    }

    /// Charge to Full Now chosen while the helper is away: the battery shows the pause is over.
    @Test(arguments: [false, true]) func chargingToFullWhileTheHelperIsAwayEndsThePause(heat: Bool) {
        let m = PausingMac()
        if heat { m.makeHot(); m.run(10) } else { m.model.startPause() }
        m.reach(61); m.run(60)
        m.mac.helperDown = true; m.run(10)
        m.prefs.values = MCLValues(featureState: 2, limit: 61); m.prefs.reported = nil
        m.mac.charging = true; m.mac.amperageMA = 3000
        for p in 62...66 { m.mac.level.percent = p; m.run(60) }
        #expect(m.model.controller.pausedAt == nil && m.model.controller.heatHoldAt == nil)
        if !heat { #expect(m.model.lastActionMessage == "Charging isn't paused any more: the battery is charging past 61%.") }
        #expect(!m.model.notices.contains { $0.contains("still no limit") }, "\(m.model.notices)")
    }

    // MARK: Whose choice is the last

    /// System Settings' 95% isn't known yet when 90% is chosen in Plateau: 90% is the later choice.
    @Test(arguments: [false, true]) func aLimitChosenInPlateauAfterSystemSettingsWins(topUp: Bool) {
        let m = PausingMac()
        if topUp { m.model.startTopUp() } else { m.model.startPause() }
        m.reach(61); m.run(62)
        m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged(); m.run(5)
        m.model.setLimit(90); m.run(60)
        #expect(m.prefs.values.limit == (topUp ? 100 : 61) && m.model.limitInForce == 90)
        m.model.stopPause(); m.model.stopTopUp(); m.run(60)
        #expect(m.prefs.values.limit == 90)
    }

    /// However the two choices fall between the helper's reports.
    @Test(arguments: Array(stride(from: 0.0, through: 30, by: 5))) func thatHoldsWheneverTheHelperReports(after: Double) {
        let m = PausingMac()
        m.model.startTopUp(); m.reach(61); m.run(60 + after)
        m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged()
        m.model.setLimit(90); m.run(60)
        m.model.stopTopUp(); m.run(60)
        #expect(m.prefs.values.limit == 90)
    }

    /// System Settings' slider passes 85% on its way to 95%, and 70% is chosen in Plateau right after.
    @Test(arguments: Array(stride(from: 0.0, through: 30, by: 5))) func aSliderDraggedInSystemSettingsDoesntOutlastPlateausChoice(after: Double) {
        let m = PausingMac()
        m.model.startTopUp(); m.reach(61); m.run(60 + after)
        m.prefs.values = MCLValues(featureState: 1, limit: 85); m.prefs.notifyChanged(); m.run(5)
        guard m.model.controller.macOSLimitLiftedFrom != nil else { return }     // 85% heard: the Top up has ended
        m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged()
        m.model.setLimit(70); m.run(60)
        m.model.stopTopUp(); m.run(60)
        #expect(m.prefs.values.limit == 70)
    }

    @Test(arguments: ["unreachable", "refuses", "no answer"]) func thatChoiceIsKeptInTheSimulatorToo(how: String) {
        let m = paused()
        m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged()
        m.model.setLimit(90)
        switch how {
        case "unreachable": m.mac.helperDown = true
        case "refuses": m.prefs.failWrites = true
        default: m.gate.losesReply = { _ in true }
        }
        m.model.simulation = true
        m.mac.helperDown = false; m.prefs.failWrites = false; m.gate.losesReply = nil
        m.run(120)
        #expect(m.prefs.values.limit == 90)
    }

    @Test(arguments: [false, true]) func thatChoiceIsKeptThroughSleepAndAnOutageToo(sleep: Bool) {
        let m = paused()
        m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged()
        m.model.setLimit(90)
        if sleep { m.model.systemWillSleep(); m.mac.now += 3600; m.model.systemDidWake() } else {
            m.mac.helperDown = true; m.run(300); m.mac.helperDown = false
        }
        m.run(60); m.model.stopPause(); m.run(60)
        #expect(m.prefs.values.limit == 90)
    }

    /// A choice in Plateau during an earlier pause says nothing about System Settings' later one.
    @Test(arguments: Array(stride(from: 5.0, through: 65, by: 10))) func anOldChoiceNeverOverrulesALaterOne(gap: Double) {
        let m = paused()
        m.model.setLimit(90); m.model.stopPause(); m.run(gap)
        m.model.startTopUp(); m.run(gap)
        m.prefs.values = MCLValues(featureState: 1, limit: 85); m.prefs.notifyChanged(); m.run(60)
        m.model.stopTopUp(); m.run(60)
        #expect(m.prefs.values.limit == 85)
    }

    @Test func quittingRightAfterThatChoiceKeepsItToo() {
        let m = paused()
        m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged()
        m.model.setLimit(90); m.model.shutdown()
        #expect(m.prefs.values.limit == 90)
    }

    /// The other order: chosen in System Settings after the choice in Plateau.
    @Test func aLimitChosenInSystemSettingsAfterPlateauWins() {
        let m = paused()
        m.model.setLimit(90); m.run(40)
        m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged(); m.run(60)
        #expect(m.prefs.values.limit == 95 && m.model.controller.pausedAt == nil)
    }

    /// 90% in Plateau, then 85% in System Settings: 85% is what `--reset` and uninstalling go back to.
    @Test func resettingAfterAPauseKeepsTheLimitChosenInSystemSettings() throws {
        let m = PausingMac()
        m.model.setLimit(90); m.reach(61); m.run(60)
        m.prefs.values = MCLValues(featureState: 1, limit: 85); m.prefs.notifyChanged(); m.reach(62); m.run(60)
        m.model.startPause(); m.reach(63); m.run(60); m.model.stopPause(); m.run(60)
        #expect(m.prefs.values.limit == 85)
        m.model.shutdown()
        _ = try #require(m.mac.service.controller).rollBack(why: "--reset", includingMacOSLimit: true)
        #expect(m.prefs.values.limit == 85)
    }

    // MARK: Quitting and updating

    /// The check is stopped before the limit goes back: while it runs the helper refuses every change, and it
    /// answers the stop at once, with the check still putting its own change back.
    @Test func quittingDuringACheckPutsTheLimitBack() {
        let m = PausingMac(policy: limitOnly)
        m.mac.setupStatus = SetupStatus(); m.model.controller.startCalibration(now: m.mac.now); m.run(60)
        #expect(m.prefs.values.limit == 100)
        check(m, .adapterControl); m.run(35)
        var asked = 0
        m.gate.onStopCheck = { m.gate.onCheckStatus = { asked += 1; if asked == 3 { check(m, nil) } } }
        m.model.shutdown()
        #expect(m.prefs.values.limit == 80)
    }

    /// 0.2.0 saved the limit to put back before it lifted it, and closed in between.
    @Test func aTopUpSavedByAnEarlierPlateauBeforeItsLiftGoesOn() {
        let m = PausingMac()
        m.model.controller.macOSLimitLiftedFrom = 80; m.model.controller.startTopUp(); m.model.save()
        m.relaunch(); m.run(30)
        #expect(m.model.controller.topUpActive && m.prefs.values.limit == 100 && m.model.lastActionMessage == nil)
        m.model.stopTopUp(); m.run(30)
        #expect(m.prefs.values.limit == 80)
    }
}
