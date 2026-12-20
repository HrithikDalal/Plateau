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
        #expect(!model.shownOn(true, feature: "Sailing mode"))
        #expect(!model.shownOn(false, feature: "Sailing mode"))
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
        #expect(!model.canUse("Charge limit") && !model.limitHeldByMacOS)
        #expect(model.timeToFullMeaningful)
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
        #expect(model.limitInputRange.lowerBound == 80, "macOS takes 80–100")
    }
}
