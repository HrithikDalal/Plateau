import Foundation
import Testing

/// What Overview's power section and the High Power settings say in each state.
@Suite("Power views: footnote, breakdown and High Power availability")
@MainActor
struct PowerViewsTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        return model
    }

    @Test func theFootnoteSaysWherePowerByComponentStands() {
        let off = FakeMac(policy: WritePolicy(adapterControl: true))
        let m1 = start(off)
        off.run(10, model: m1)
        #expect(m1.powerFlowFootnote.hasSuffix("off until a supervised check of powermetrics on this Mac."))

        let on = FakeMac(policy: WritePolicy(powerMetrics: true))
        on.powerMetricsOutput = .success(PowerMetricsParseTests.modern)
        let m2 = start(on)
        #expect(m2.powerFlowFootnote.hasSuffix("waiting for the helper's first sample."))
        m2.powerBreakdown.wanted = true
        on.run(20, every: 5, model: m2)
        #expect(m2.currentPowerSample != nil)
        #expect(m2.powerFlowFootnote.contains("come from powermetrics"))

        let sim = FakeMac(policy: WritePolicy(powerMetrics: true))
        let m3 = start(sim)
        m3.simulation = true
        #expect(m3.powerFlowFootnote.hasSuffix("isn't part of the simulator."))
    }

    @Test func wattsAreReadable() {
        #expect(PowerBreakdownFormat.watts(1234.56) == "1.2 W")
        #expect(PowerBreakdownFormat.watts(15_400) == "15 W")
        #expect(PowerBreakdownFormat.watts(0) == "0.0 W")
    }

    @Test func highPowerRowFollowsItsSwitchAndTheHelper() {
        let off = FakeMac(policy: WritePolicy(adapterControl: true))
        let m1 = start(off)
        #expect(m1.feature("High Power Mode rules")?.state == .writeDisabled)
        #expect(!m1.canSwitchEnergyMode)

        let on = FakeMac(policy: WritePolicy(powerMode: true))
        let m2 = start(on)
        #expect(m2.feature("High Power Mode rules")?.state == .works)
        #expect(m2.canSwitchEnergyMode)
        on.helperDown = true
        on.run(30, model: m2)
        #expect(m2.feature("High Power Mode rules")?.state != .works)
    }

    @Test func powerByComponentFollowsItsSwitch() {
        let m1 = start(FakeMac(policy: WritePolicy(adapterControl: true)))
        #expect(m1.feature("Per-component power breakdown (SoC/display/USB)")?.state == .writeDisabled)
        let m2 = start(FakeMac(policy: WritePolicy(powerMetrics: true)))
        #expect(m2.feature("Per-component power breakdown (SoC/display/USB)")?.state == .approximate)
    }
}
