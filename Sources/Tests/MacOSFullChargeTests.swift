import Foundation
import Testing

private let fcT0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("macOS's own full charge past its limit: the watch")
struct MacOSFullChargeWatchTests {
    @Test func countsOnlyAfterAMinuteOfChargingPastTheLimit() {
        var w = MacOSFullChargeWatch()
        let r1 = w.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0)
        #expect(!r1)
        #expect(w.chargingPastLimit, "automatic discharge waits from the first reading")
        let r2 = w.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0 + 59)
        #expect(!r2)
        let r3 = w.update(macOSLimit: 80, percent: 82, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0 + 60)
        #expect(r3)
    }

    @Test func aBreakInTheRunStartsItAgain() {
        var w = MacOSFullChargeWatch()
        w.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0)
        w.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: false, plateauExplains: false, now: fcT0 + 30)
        #expect(!w.chargingPastLimit)
        w.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0 + 40)
        let r4 = w.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0 + 90)
        #expect(!r4)
        let r5 = w.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0 + 100)
        #expect(r5)
    }

    @Test func staysAfterTheChargingStopsUntilUnplugOrBackAtTheLimit() {
        var w = MacOSFullChargeWatch()
        w.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0)
        w.update(macOSLimit: 80, percent: 90, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0 + 60)
        let r6 = w.update(macOSLimit: 80, percent: 100, pluggedIn: true, charging: false, plateauExplains: false, now: fcT0 + 3600)
        #expect(r6)
        #expect(!w.chargingPastLimit, "full and not charging: automatic discharge may go ahead")
        let r7 = w.update(macOSLimit: 80, percent: 100, pluggedIn: false, charging: false, plateauExplains: false, now: fcT0 + 3700)
        #expect(!r7)

        var v = MacOSFullChargeWatch()
        v.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0)
        v.update(macOSLimit: 80, percent: 81, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0 + 60)
        let r8 = v.update(macOSLimit: 80, percent: 80, pluggedIn: true, charging: false, plateauExplains: false, now: fcT0 + 120)
        #expect(!r8)
    }

    @Test func notCountedWhenPlateauExplainsItOrThereIsNoMacOSLimit() {
        for (limit, explains) in [(80, true), (nil, false), (100, false)] as [(Int?, Bool)] {
            var w = MacOSFullChargeWatch()
            w.update(macOSLimit: limit, percent: 90, pluggedIn: true, charging: true, plateauExplains: explains, now: fcT0)
            let r9 = w.update(macOSLimit: limit, percent: 91, pluggedIn: true, charging: true, plateauExplains: explains, now: fcT0 + 120)
            #expect(!r9)
            #expect(!w.chargingPastLimit)
        }
    }

    @Test func chargingUpToTheLimitIsntIt() {
        // macOS tops up while the percent already reads the limit; minutes of that aren't "past it".
        var w = MacOSFullChargeWatch()
        for t in stride(from: 0.0, through: 300, by: 30) {
            w.update(macOSLimit: 80, percent: t < 30 ? 79 : 80, pluggedIn: true, charging: true, plateauExplains: false, now: fcT0 + t)
        }
        #expect(!w.active && !w.chargingPastLimit)
    }
}

@Suite("macOS's own full charge: what the controller does")
struct MacOSFullChargeControllerTests {
    func snap(_ percent: Int, charging: Bool = true) -> BatterySnapshot {
        BatterySnapshot(timestamp: fcT0, percent: percent, isPluggedIn: true, isCharging: charging, amperageMA: charging ? 3000 : 0)
    }

    @Test func automaticDischargeWaitsAndTheReasonSaysWhy() {
        var c = ChargeController()
        var settings = ChargeSettings()
        settings.chargeLimit = 80
        settings.automaticDischarge = true
        let out = c.step(snap(85), settings: settings, now: fcT0, macOSChargingToFull: true)
        #expect(out.adapterEnabled, "no automatic discharge against macOS's full charge")
        #expect(out.mode == .charging)
        #expect(out.reason == "macOS is charging past its 80% limit to 100%")
        let normal = c.step(snap(85), settings: settings, now: fcT0)
        #expect(!normal.adapterEnabled && normal.mode == .discharging, "otherwise it discharges as before")
    }

    @Test func aDischargeStartedByHandStillRuns() throws {
        var c = ChargeController()
        try c.startDischarge(to: 80, current: snap(85))
        let out = c.step(snap(85), settings: ChargeSettings(), now: fcT0, macOSChargingToFull: true)
        #expect(!out.adapterEnabled && out.mode == .discharging)
    }
}

@Suite("macOS's own full charge: in the app")
@MainActor
struct MacOSFullChargeAppTests {
    func start(_ prefs: FakeMacOSLimit, policy: WritePolicy = WritePolicy()) -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: policy, macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return (mac, model)
    }

    @Test func explainedAfterAMinuteOfChargingPastMacOSsLimit() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs)
        #expect(model.limitHeldByMacOS)
        mac.level.percent = 81
        mac.charging = true
        mac.run(30, model: model)
        #expect(!model.macOSFullCharge.active)
        #expect(model.requested.reason == "macOS is charging past its 80% limit to 100%")
        mac.run(60, model: model)
        #expect(model.macOSFullCharge.active)
        #expect(model.notices.contains { $0.hasPrefix("macOS is charging past its 80% Charge Limit, to 100%.") })
        mac.level.percent = 100
        mac.charging = false
        mac.run(10, model: model)
        #expect(model.notices.contains { $0.hasPrefix("macOS charged past its 80% Charge Limit.") })
        mac.cablePluggedIn = false
        mac.run(10, model: model)
        #expect(!model.macOSFullCharge.active)
        #expect(!model.notices.contains { $0.contains("past its 80% Charge Limit") })
    }

    /// Automatic discharge waits while macOS charges past its limit, then goes ahead once the battery is
    /// full and no longer charging (on purpose: a full charge every few weeks isn't meant to be kept).
    @Test func automaticDischargeWaitsOnlyWhileMacOSCharges() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs, policy: WritePolicy(adapterControl: true))
        model.settings.automaticDischarge = true
        mac.level.percent = 81
        mac.charging = true
        mac.run(120, model: model)
        #expect(!mac.chargerOff, "the charger is never switched off during macOS's full charge")
        mac.level.percent = 100
        mac.charging = false
        mac.run(20, model: model)
        #expect(mac.chargerOff, "once full and no longer charging, the automatic discharge goes ahead as before")
    }

    /// Plateau reads macOS's limit only now and then; until it sees the 100% it set for Top up, the old
    /// reading says 80% while the battery charges past it. That's Top up, not macOS's full charge.
    @Test func topUpWithAStaleReadingOfMacOSsLimitIsntTakenForIt() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        prefs.powerAgentFollows = false               // battlimit keeps showing 80%
        let (mac, model) = start(prefs, policy: WritePolicy(adapterControl: true, macOSChargeLimit: true))
        model.toggleTopUp()
        #expect(model.controller.topUpActive)
        mac.level.percent = 85
        mac.charging = true
        mac.run(180, model: model)
        #expect(model.macOSLimit == 80, "the reading is stale on purpose")
        #expect(!model.macOSFullCharge.active)
        #expect(!model.notices.contains { $0.contains("past its 80% Charge Limit") })
    }

    @Test func topUpIsntTakenForIt() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs, policy: WritePolicy(adapterControl: true, macOSChargeLimit: true))
        model.toggleTopUp()
        mac.level.percent = 85
        mac.charging = true
        mac.run(180, model: model)
        #expect(!model.macOSFullCharge.active)
        #expect(!model.notices.contains { $0.contains("past its") })
    }
}
