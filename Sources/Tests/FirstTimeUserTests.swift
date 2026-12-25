import Foundation
import Testing

/// What a first-time user reads: each line is true in the state it shows in.
@Suite("First-time user: words that are true where they show")
@MainActor
final class FirstTimeUserTests {
    private var macs: [FakeMac] = []

    /// A Mac as bought: macOS's Charge Limit off, no Plateau helper.
    private func start(installed: Bool = false, percent: Int = 60, charging: Bool = true,
                       policy: WritePolicy = .disabled, limit: SystemChargeLimit = SystemChargeLimit(.none)) -> AppModel {
        let mac = FakeMac(policy: policy)
        mac.installed = installed
        mac.level.percent = percent
        mac.charging = charging
        macs.append(mac)
        let model = mac.launch { $0.readSystemLimit = { limit } }
        mac.run(20, model: model)
        return model
    }

    /// The right-click menu's first line (`MenuBarMenu.buildMenu`; the views aren't built into the tests).
    private func menuLine(_ model: AppModel) -> String { "\(model.snapshot?.percent ?? 0)%, \(model.reasonLine.lowercasedFirst)" }

    /// Nothing holds a limit, so the right-click menu promises none, as the popover doesn't.
    @Test func theMenuNamesNoLimitWhenNothingHoldsOne() {
        let charging = start()
        #expect(charging.nothingHoldsALimit)
        #expect(menuLine(charging) == "60%, charging to 100%")
        let resting = start(percent: 85, charging: false)
        #expect(menuLine(resting) == "85%, plugged in, not charging")
    }

    /// The charts draw no limit line then either: below the saved limit it was a solid "Limit 80%".
    @Test func theChartsMarkNoLimitWhenNothingHoldsOne() {
        let off = start()
        #expect(off.isEnforced, "solid, so the chart said the limit holds")
        #expect(off.chartLimit == nil)
        let held = start(limit: SystemChargeLimit(.limits([.init(soc: 80, reason: "manualChargeLimit", terminated: false)])))
        #expect(held.chartLimit == 80)
    }

    /// A helper built from other code that still speaks this Plateau's protocol is "a different version", and
    /// its features work: the Helper section mustn't call them off.
    @Test func anOlderHelperThatStillAnswersKeepsItsFeatures() {
        let model = start(installed: true, percent: 80, charging: false, policy: WritePolicy(adapterControl: true))
        let state = HelperSetupState.from(unused: false, connection: model.helper, helperBuild: "older", ours: BuildInfo.helperSource,
                                          filesInstalled: true)
        #expect(state == .differentCode)
        #expect(model.canUse(.discharge))
    }

    /// "Remove anyway" goes on although macOS's limit couldn't be put back, so it mustn't say everything was undone.
    @Test func removingAnywayDoesntClaimEverythingWasUndone() {
        for forget in [false, true] {
            let anyway = AppModel.result(of: .remove(acceptLeftovers: true, forget: forget), .finished(status: 0, output: ""), stoppedNow: false)
            #expect(!anyway.text.contains("undone") && anyway.text.contains("check it in System Settings"), "\(anyway.text)")
        }
    }

    @Test func aRefusedDischargeEndsWithOneFullStop() {
        let model = start(installed: true, percent: 80, charging: false, policy: WritePolicy(adapterControl: true),
                          limit: SystemChargeLimit(.limits([.init(soc: 80, reason: "manualChargeLimit", terminated: false)])))
        #expect(model.canUse(.discharge))
        model.confirmLink = { _ in true }
        model.handle(url: URL(string: "plateau://discharge/5")!)
        #expect(model.lastActionMessage == "Discharge didn't start: discharge target must be at least 10%.")
    }
}
