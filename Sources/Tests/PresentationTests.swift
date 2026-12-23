import Foundation
import Testing

/// What the screens show, from `AppModel+Presentation.swift`, on the fake Mac.
@Suite("Presentation: what the chip, gauge and switches show")
@MainActor
struct PresentationTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        return model
    }

    @Test func plateausDischargeShowsAsDischargingWhileMacOSSaysUnplugged() {
        let mac = FakeMac()
        mac.level.percent = 90
        let model = start(mac)
        model.startDischarge(to: 60)
        mac.run(10, model: model)
        #expect(model.isEnforced)
        #expect(model.physical?.pluggedIn == true, "a charger Plateau holds off still counts as connected")
        #expect(model.displayMode == .discharging)
    }

    @Test func aSwitchForAFeatureThatCantRunShowsOff() {
        let mac = FakeMac(policy: .disabled)
        let model = start(mac)
        #expect(!model.shownOn(true, feature: .discharge))
        #expect(!model.shownOn(false, feature: .discharge))
    }

    @Test func theSimulatorProperIsNotThePreview() {
        let mac = FakeMac()
        let model = start(mac)
        #expect(!model.isPureSimulation)
        model.simulation = true
        #expect(model.isPureSimulation)
        model.previewProbe = HardwareProbe(smcAvailable: true)
        #expect(!model.isPureSimulation)
    }

    /// macOS holds 80% and Plateau can't pause charging: the fake Mac as it is on 2026-12-20.
    func underMacOSsLimit(_ mac: FakeMac) -> AppModel {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return model
    }

    @Test func notChargingBelowTheLimitIsNotCalledPaused() {
        let mac = FakeMac(policy: .disabled)
        mac.level.percent = 78
        let model = underMacOSsLimit(mac)
        mac.run(10, model: model)
        #expect(model.isEnforced)
        #expect(model.observed == .notCharging)
        #expect(model.statusTitle == "Not charging", "nobody paused anything")
        #expect(model.reasonLineUnderGauge?.contains("80%") == true, "below the limit, the line says where it stands")
    }

    @Test func aWeakChargerIsBatteryAssistingNotADischarge() {
        let mac = FakeMac(policy: .disabled)
        mac.level.percent = 70
        mac.amperageMA = -900
        let model = underMacOSsLimit(mac)
        mac.run(10, model: model)
        #expect(model.observed == .batteryAssisting)
        #expect(model.statusTitle == "Battery assisting")
        #expect(model.reasonLineUnderGauge == nil, "the readout already says the battery is helping")
        #expect(model.requested.mode != .discharging || !model.requestedIsTrue)
    }

    /// 2026-12-21 on this Mac: macOS's limit lowered to 80% at 85%. macOS ran the Mac on battery with the
    /// charger giving 0.2 W; Plateau said "Battery assisting" and offered Discharge to 80%.
    @Test func macOSBringingTheBatteryDownIsNamedAndNotOfferedAgain() {
        let mac = FakeMac()                  // the charger switch allowed, so Discharge could otherwise start
        mac.level.percent = 85
        mac.amperageMA = -2100
        mac.adapterInputW = 0.2
        let model = underMacOSsLimit(mac)
        mac.run(10, model: model)
        #expect(model.macOSLoweringTo == 80)
        #expect(model.observed == .comingDown(to: 80))
        #expect(model.statusTitle == "Coming down to 80%")
        #expect(model.reasonLineUnderGauge == nil, "the readout already says it")
        #expect(MacOSLowering.line(limit: 80, compact: false) == "Plugged in, macOS runs the Mac on battery until its 80% limit")
        #expect(MacOSLowering.line(limit: 80, compact: true) == "Plugged in, on battery until 80%")
        #expect(model.dischargeBlocker?.short == "macOS is doing it", "the popover's Discharge to 80% would repeat it")
        #expect(model.dischargeBlocker(to: 60) == nil, "Charge Control's lower target isn't what macOS is doing")
        #expect(!model.chargerShownOff && !mac.chargerOff, "Plateau started nothing")
    }

    @Test func aWeakChargerAboveTheLimitIsStillBatteryAssisting() {
        let mac = FakeMac()
        mac.level.percent = 85
        mac.amperageMA = -900
        mac.adapterInputW = 25
        let model = underMacOSsLimit(mac)
        mac.run(10, model: model)
        #expect(model.macOSLoweringTo == nil)
        #expect(model.observed == .batteryAssisting)
        #expect(model.dischargeBlocker?.short != "macOS is doing it")
    }

    @Test func withoutTheChargersReadingItStaysBatteryAssisting() {
        let mac = FakeMac(policy: .disabled)
        mac.level.percent = 85
        mac.amperageMA = -2100
        let model = underMacOSsLimit(mac)
        mac.run(10, model: model)
        #expect(model.observed == .batteryAssisting, "a weak charger and macOS lowering look the same without it")
    }

    @Test func onBatteryTheGaugeLineDoesNotRepeatTheReadout() {
        let mac = FakeMac()
        mac.level.percent = 75
        mac.cablePluggedIn = false
        let model = start(mac)
        mac.run(10, model: model)
        #expect(model.observed == nil, "Plateau's own On battery mode is true here")
        #expect(model.reasonLineUnderGauge == nil, "the readout already says On battery")
    }

    @Test func timeToFullShowsWhereNothingHoldsTheLimit() {
        let mac = FakeMac(policy: .disabled)
        mac.level.percent = 60
        mac.charging = true
        let model = start(mac)               // no macOS limit, no way to pause: the battery charges to 100%
        mac.run(10, model: model)
        #expect(!model.canUse(.chargeLimit) && !model.limitHeldByMacOS)
        #expect(model.timeToFullMeaningful)
    }

    /// On this Mac a heat pause switches the charger off, so the battery powers the Mac on purpose: that's
    /// the pause, confirmed by the helper like a discharge, not a weak charger. The chip, the line under the
    /// gauge and the menu say why the charger is off.
    @Test func aHeatPauseShowsAsTooWarmWithItsReason() {
        let mac = FakeMac()
        mac.level.percent = 60
        mac.charging = true
        mac.amperageMA = 3000
        mac.temperatureC = 37
        let model = start(mac)
        model.settings.heatProtectionEnabled = true
        model.settings.maxTemperatureC = 35
        mac.run(10, model: model)
        #expect(mac.chargerOff && model.requested.mode == .heatPaused)
        mac.amperageMA = -2000                  // the battery powering the Mac
        mac.run(10, model: model)
        #expect(model.isEnforced && model.chargerShownOff)
        #expect(model.observed == nil)
        #expect(model.statusTitle == ControlMode.heatPaused.displayTitle)
        #expect(model.reasonLine == model.requested.reason)
        #expect(model.reasonLineUnderGauge == model.requested.reason)
    }

    @Test func plateausOwnModeKeepsItsWords() {
        let mac = FakeMac()
        mac.level.percent = 90
        let model = start(mac)
        model.startDischarge(to: 60)
        mac.run(10, model: model)
        #expect(model.observed == nil)
        #expect(model.statusTitle == ControlMode.discharging.displayTitle)
    }

    @Test func timeToFullOnlyWhereTheBatteryIsHeadedThere() {
        let mac = FakeMac(policy: .disabled)
        mac.level.percent = 60
        mac.charging = true
        mac.minutesToFull = 18
        let model = underMacOSsLimit(mac)
        mac.run(10, model: model)
        #expect(model.limitInForce == 80)
        #expect(!model.timeToFullMeaningful, "under an 80% limit the battery never reaches full")
        #expect(MenuBarStyle.iconAndTime.text(for: model.snapshot, toFullMeaningful: model.timeToFullMeaningful) == "60%")
        #expect(MenuBarStyle.iconAndTime.text(for: model.snapshot, toFullMeaningful: true) == "0:18")
    }

    @Test func anUnreadableBatterySaysSoInsteadOfReadingForever() {
        let mac = FakeMac()
        var hooks = mac.hooks
        hooks.readBattery = { _ in nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        #expect(model.snapshot == nil)
        #expect(model.batteryReadFailing && model.readingLost, "the popover shows a solid warning in place of \"Reading the battery…\"")
        #expect(model.warnings.contains("Battery status unreadable."))
    }

    @Test func theLimitInputFollowsWhoSetsTheLimit() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(macOSChargeLimit: true), macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        #expect(model.canSetMacOSLimit)
        #expect(model.limitInputRange == LimitInput.range(macOSLimit: true))
        #expect(model.limitInputRange.lowerBound == 50, "under System Settings' 80%")
    }
}
