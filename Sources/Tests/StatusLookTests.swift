import Foundation
import Testing

/// The overhaul's two state-driven looks: a solid status chip while something is happening, and the
/// gauge's highlight that drifts with the flow of energy.
@Suite("Status look: solid chip and gauge flow")
@MainActor
struct StatusLookTests {
    func start(policy: WritePolicy = WritePolicy(adapterControl: true), percent: Int = 85) -> (FakeMac, AppModel) {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: policy, macOSLimit: prefs)
        mac.level.percent = percent
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return (mac, model)
    }

    @Test func restingIsTintedAndStill() {
        let (mac, model) = start(percent: 80)
        mac.run(10, model: model)
        #expect(!model.statusIsActive)
        #expect(model.gaugeFlow == .none)
    }

    @Test func aDischargeIsSolidAndFlowsOut() {
        let (mac, model) = start(percent: 90)
        model.run(.discharge)
        mac.run(10, model: model)
        #expect(model.isEnforced && model.displayMode == .discharging)
        #expect(model.statusIsActive)
        #expect(model.gaugeFlow == .outOf)
    }

    @Test func chargingFlowsInWhoeverStartedIt() {
        let (mac, model) = start(percent: 50)
        mac.charging = true
        mac.run(10, model: model)
        #expect(model.snapshot?.isCharging == true)
        #expect(model.gaugeFlow == .into)
        #expect(model.statusIsActive == model.isEnforced)
    }

    /// No way to hold the battery (no helper switch, macOS's limit off) and charging past the limit: the
    /// chip is dashed "Not enforced", never solid, though the battery is charging and the gauge flows.
    @Test func notEnforcedIsNeverSolid() {
        let prefs = FakeMacOSLimit(state: 0, limit: 80)
        let mac = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        mac.level.percent = 85
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.charging = true
        mac.run(10, model: model)
        #expect(!model.isEnforced && model.observed == .charging)
        #expect(!model.statusIsActive)
        #expect(model.gaugeFlow == .into)
    }
}

/// Designer r2 minor 9: the limit mark isn't solid while the battery charges above the limit.
@Suite("Limit mark: dashed while charging above the limit")
@MainActor
struct LimitMarkTests {
    func model(percent: Int, charging: Bool) -> (FakeMac, AppModel) {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        mac.level.percent = percent
        mac.charging = charging
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(5, model: model)
        return (mac, model)
    }

    @Test func chargingAboveTheLimitIsntDrawnAsHolding() {
        let (mac, m) = model(percent: 85, charging: true)
        #expect(m.isEnforced, "macOS holds the limit, so Plateau's mode stands")
        #expect(!m.limitMarkHolds)
        withExtendedLifetime(mac) {}
    }

    @Test func atTheLimitNotChargingIsHolding() {
        let (mac, m) = model(percent: 80, charging: false)
        #expect(m.limitMarkHolds)
        withExtendedLifetime(mac) {}
    }
}

/// Architect r3 M1: the power-flow diagram's charger follows what the helper confirmed, not the request.
@Suite("Power flow: the charger as confirmed")
@MainActor
struct PowerFlowChargerTests {
    @Test func aFailedChargerSwitchStillDrawsTheChargerOn() {
        let mac = FakeMac()
        mac.level.percent = 70
        mac.smc.failWrite = { key, bytes in key == "CHIE" && bytes == [0x08] }
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 50)
        mac.run(10, model: model)
        #expect(!model.requested.adapterEnabled, "Plateau asked for the charger off")
        #expect(!mac.chargerOff)
        #expect(model.powerFlowChargerOn)
    }

    @Test func aConfirmedSwitchDrawsItOff() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 50)
        #expect(!model.powerFlowChargerOn)
    }
}
