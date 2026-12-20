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
