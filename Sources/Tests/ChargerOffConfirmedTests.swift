import Foundation
import Testing

/// A charger the helper didn't switch off never reads as "Discharging", whatever the reason: a write that
/// failed, or a refusal (here: no sleep notifications). One it did switch off is shown at once.
@Suite("A wanted charger-off counts only once the helper confirms it")
@MainActor
struct ChargerOffConfirmedTests {
    @Test func aChargerWriteThatFailsIsntShownAsDischarging() {
        let mac = FakeMac()
        mac.smc.failWrite = { key, bytes in key == "CHIE" && bytes == [0x08] }
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.startDischarge(to: 60)
        mac.run(30, model: model)
        #expect(!mac.chargerOff, "the fake charger stayed on")
        #expect(!model.requested.adapterEnabled, "Plateau still wants it off")
        #expect(!model.isEnforced)
        #expect(model.statusTitle != "Discharging")
        #expect(model.notices.contains { $0.contains("hasn't confirmed") })
    }

    @Test func aRefusedDischargeIsNotEnforcedAndSaysWhy() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.service.sleepGuardAvailable = false
        mac.level.percent = 90
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 60)
        mac.run(40, model: model)
        #expect(!mac.chargerOff)
        #expect(model.chargerOffRefusal?.contains("no sleep notifications") == true)
        #expect(!model.isEnforced)
        #expect(!model.statusIsActive && model.gaugeFlow == .none)
        #expect(model.notices.contains { $0.hasPrefix("The helper didn't switch the charger off: no sleep notifications") })
    }

    @Test func aDischargeThatRunsHasNoRefusal() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 90
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 60)
        mac.run(40, model: model)
        #expect(mac.chargerOff && model.chargerOffRefusal == nil && model.isEnforced)
    }

    @Test func theReasonIsTakenFromTheBrackets() {
        #expect(AppModel.chargerOffRefusal(in: ["every change (another program)", "disable adapter (the Mac is going to sleep)"]) == "the Mac is going to sleep")
        #expect(AppModel.chargerOffRefusal(in: ["every change (another program)"]) == nil, "only the charger's own refusal")
        #expect(AppModel.chargerOffRefusal(in: []) == nil)
    }

    @Test func theHelpersReplyIsShownWithoutWaitingForAReading() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        #expect(model.startDischarge(to: 50) == nil)
        #expect(mac.chargerOff, "the fake helper switched the charger off")
        #expect(model.chargerHeldOff, "shown straight away")
        #expect(model.isEnforced)
        #expect(!model.notices.contains { $0.contains("hasn't confirmed") })
    }

    @Test func theSimulatorShowsItAtOnceToo() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.simulation = true
        model.sim.charge = 70
        model.tick(advanceSimulation: false)
        #expect(model.startDischarge(to: 50) == nil)
        #expect(model.chargerHeldOff)
    }
}
