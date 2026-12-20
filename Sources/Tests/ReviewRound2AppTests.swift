import Foundation
import Testing

/// Review round 2, architect MAJOR: a charger the helper didn't switch off must never read as
/// "Discharging", whatever the reason (a write that failed, a refusal, defaults while the other app runs).
@Suite("Round 2: a wanted charger-off counts only once the helper confirms it")
@MainActor
struct ReviewRound2AppTests {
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

    @Test func aConfirmedChargerOffIsEnforced() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.startDischarge(to: 60)
        mac.run(10, model: model)
        #expect(mac.chargerOff)
        #expect(model.isEnforced)
        #expect(!model.notices.contains { $0.contains("hasn't confirmed") })
    }
}

/// UX r3 R3-1: a discharge the helper has confirmed is shown as running at once, not one reading later.
@Suite("Discharge shown as soon as the helper confirms")
@MainActor
struct DischargeConfirmedAtOnceTests {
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

    @Test func anUnreadableBatteryKeepsItsNoticeWhenAReplyArrives() {
        let mac = FakeMac()
        var readable = true
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable ? read($0) : nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        readable = false
        mac.run(5, model: model)
        model.refreshHelper(force: true)
        #expect(model.batteryReadFailing && model.warnings.contains(AppModel.batteryUnreadableNotice))
    }
}
