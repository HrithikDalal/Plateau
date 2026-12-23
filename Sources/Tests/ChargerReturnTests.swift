import Foundation
import Testing

/// Between asking for the charger back and the helper's reply: a later reading can confirm it; until then
/// it's shown as asked for, never as unplugged.
@Suite("The charger asked back on")
@MainActor
struct ChargerReturnTests {
    /// After a Stop the app doesn't call it "On battery" until the next reading.
    @Test func aStopDoesntReadAsOnBatteryBeforeTheNextReading() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 50)
        mac.run(5, model: model)
        #expect(model.chargerHeldOff && model.snapshot?.isPluggedIn == false, "this Mac reports the charger off as unplugged")
        model.stopDischarge()
        #expect(!model.chargerHeldOff)
        #expect(model.effectivelyPluggedIn, "still plugged in until the next reading")
        #expect(model.topUpBlocker?.short != "Plug in first")
        mac.run(5, model: model)
        #expect(model.effectivelyPluggedIn)
    }

    /// An ordinary Stop doesn't flash "asked back on" before the reply.
    @Test func anOrdinaryStopDoesntFlashAskedBackOn() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        _ = model.startDischarge(to: 50)
        mac.run(10, model: model)
        mac.replyDelay = 1                         // the reply is a second late
        model.stopDischarge()
        #expect(!model.chargerReturnAsked, "not within the first two seconds")
        withExtendedLifetime(mac) {}
    }

    /// A Stop's bridge doesn't carry into the simulator.
    @Test func theStopBridgeDoesntCarryIntoTheSimulator() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        _ = model.startDischarge(to: 50)
        mac.run(5, model: model)
        model.stopDischarge()
        model.sim = SimulatedBattery(charge: 60, pluggedIn: false)
        model.simulation = true
        #expect(!model.effectivelyPluggedIn, "the pretend battery is unplugged")
    }

    /// Replies lost during an automatic discharge: the app asks for the charger back at once and, until
    /// the helper confirms, says so instead of "switched off".
    @Test func aReturnNotYetConfirmedIsShownAsAsked() {
        let mac = FakeMac()
        mac.level.percent = 95
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(mac.chargerOff && model.chargerHeldOff && !model.chargerReturnAsked)
        mac.replyDelay = 30                        // replies lost; the helper still acts
        mac.run(40, model: model)
        #expect(model.requested.adapterEnabled, "the app wants the charger back")
        #expect(model.chargerHeldOff, "the release isn't confirmed during the link error")
        #expect(model.lastSentAsksChargerOn && !mac.chargerOff, "the retry carried the request")
        #expect(!model.chargerShownOff, "the battery rests at the limit, and that reading confirms it")
        mac.replyDelay = 0
        mac.run(150, model: model)
        #expect(!model.chargerReturnAsked, "nothing left unconfirmed once replies arrive")
    }

    /// A reading that shows the battery charging confirms a charger asked back on.
    @Test func aChargingReadingConfirmsTheChargerAskedBack() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        _ = model.startDischarge(to: 50)
        mac.run(10, model: model)
        #expect(model.chargerShownOff)
        mac.replyDelay = 30                        // replies lost; the helper still acts
        model.stopDischarge()
        mac.charging = true                        // once the charger is back, the battery charges
        mac.amperageMA = 2000
        mac.run(20, model: model)
        #expect(!mac.chargerOff, "the helper switched it back on")
        #expect(model.chargerHeldOff, "the reply that would confirm it is lost")
        let s = model.snapshot
        #expect(s?.isPluggedIn == true && (s?.isCharging == true || (s?.amperageMA ?? 0) > 50), "the reading shows it charging")
        #expect(!model.chargerShownOff && !model.chargerReturnAsked, "the reading confirms it")
        #expect(model.powerFlowChargerOn)
        mac.charging = false; mac.amperageMA = -800  // no charge flowing: nothing confirms it, so it stays "asked"
        mac.run(5, model: model)
        #expect(model.chargerHeldOff && model.chargerReturnAsked)
    }

    /// A charger asked back on is confirmed by a later reading with the battery resting, not only charging.
    @Test func aRestingBatteryConfirmsTheChargerAskedBack() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        _ = model.startDischarge(to: 50)
        mac.amperageMA = -900                      // draining while the charger is off
        mac.run(10, model: model)
        #expect(model.chargerShownOff)
        mac.amperageMA = 0                         // as the charger comes back, the battery rests
        mac.replyDelay = 30                        // replies lost; the helper still acts
        model.stopDischarge()
        // A reading from before the ask that happens to say "plugged, resting" (a Mac that reports the
        // cable while the charger is off) confirms nothing.
        var old = model.snapshot!
        old.isPluggedIn = true
        old.amperageMA = 0
        old.timestamp = (model.chargerOnAskedAt ?? Date()) - 1
        model.snapshot = old
        #expect(model.chargerShownOff, "the reading is from before the ask")
        mac.run(10, model: model)
        #expect(!mac.chargerOff && model.chargerHeldOff, "back on, unconfirmed by the helper")
        #expect(!model.chargerShownOff && model.powerFlowChargerOn, "a later reading, plugged and resting, confirms it")
    }

    /// Replies lost during an automatic discharge: whatever the build's retry, the charger is never shown
    /// as unplugged ("On battery") while the helper still holds it off.
    @Test func neverShownUnpluggedWhileTheHelperHoldsItOff() {
        let mac = FakeMac()
        mac.level.percent = 95
        mac.amperageMA = -900
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(mac.chargerOff && model.chargerShownOff)
        mac.replyDelay = 30                        // replies lost; the helper still acts
        var wrong: [Int] = []
        for t in stride(from: 5, through: 160, by: 5) {
            mac.run(5, model: model)
            if mac.chargerOff && !model.chargerShownOff { wrong.append(t) }
            if mac.chargerOff, let p = model.physical, !p.pluggedIn { wrong.append(-t) }
        }
        #expect(wrong.isEmpty, "seconds shown on or unplugged while the charger was off: \(wrong)")
    }

    /// A reply a moment late doesn't flash "hasn't confirmed"; one that stays missing still does.
    @Test func theNoticeWaitsForAnOverdueReply() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        mac.smc.failWrite = { key, bytes in key == "CHIE" && bytes == [0x08] }
        _ = model.startDischarge(to: 50)
        #expect(!model.notices.contains { $0.contains("hasn't confirmed") }, "not at once")
        mac.run(5, model: model)
        #expect(model.notices.contains { $0.contains("hasn't confirmed") }, "but once it's overdue")
    }
}
