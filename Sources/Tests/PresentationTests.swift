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
