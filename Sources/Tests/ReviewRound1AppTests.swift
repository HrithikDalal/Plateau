import Foundation
import Testing

/// Review round 1, app-side fixes: Top up's reason, and a stop for an automatic discharge.
@Suite("Review round 1: Top up's reason and stopping automatic discharge")
@MainActor
struct ReviewRound1AppTests {
    func start(policy: WritePolicy, percent: Int = 90, installed: Bool = true) -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: policy)
        mac.installed = installed
        mac.level.percent = percent
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        return (mac, model)
    }

    @Test func topUpWithNoWayToPauseSaysSo() {
        let (_, model) = start(policy: WritePolicy(adapterControl: true))
        #expect(model.feature(.topUp)?.state == .unsupported)
        #expect(model.topUpBlocker?.full.hasPrefix("Plateau has no verified way to pause charging here") == true)
    }

    @Test func anAutomaticDischargeCanBeStoppedFromThePopover() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true), percent: 95)
        model.settings.automaticDischarge = true
        mac.run(20, model: model)
        #expect(model.automaticDischargeRunning && mac.chargerOff)
        #expect(model.quickItems.first == AppModel.QuickItem(title: "Stop discharge", action: .stopDischarge))
        model.run(.stopDischarge)
        mac.run(10, model: model)
        #expect(!model.settings.automaticDischarge && !mac.chargerOff)
        #expect(model.lastActionMessage == "Automatic discharge is off now. Switch it on again in Charge Control.")
    }
}
