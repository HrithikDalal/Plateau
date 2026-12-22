import Foundation
import Testing

/// Architect round 1, M1: the helper answers ok but refuses to switch the charger off (here: no sleep
/// notifications). The app must not show "Discharging": not enforced, with the helper's reason.
@Suite("A refused charger-off is shown, not hidden")
@MainActor
struct RefusedChargerOffTests {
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
        #expect(AppModel.chargerOffRefusal(in: ["pause charging (charge-inhibit writes disabled)", "disable adapter (the Mac is going to sleep)"]) == "the Mac is going to sleep")
        #expect(AppModel.chargerOffRefusal(in: ["every change (another program)"]) == nil, "only the charger's own refusal")
        #expect(AppModel.chargerOffRefusal(in: ["pause charging (charge-inhibit writes disabled)"]) == nil)
        #expect(AppModel.chargerOffRefusal(in: []) == nil)
    }
}
