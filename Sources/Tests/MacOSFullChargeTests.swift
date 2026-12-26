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

    /// Charge to Full Now switches the limit off (seen on a Mac), so it's never what charges past one that's on.
    @Test func theNoticeDoesntBlameChargeToFullNow() {
        for charging in [true, false] { #expect(!MacOSFullChargeWatch.notice(limit: 80, charging: charging).contains("Full Now")) }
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

    /// A heat pause on the charger switch during macOS's full charge. With the charger off nothing charges,
    /// so macOS doesn't read as charging to full, nor for the first readings after the charger is back (the
    /// gauge lags). Automatic discharge waits through the pause and the charging window after it, instead
    /// of undoing the charge.
    @Test func aHeatPauseDoesntEndAutomaticDischargesWait() {
        var c = ChargeController()
        var s = ChargeSettings()
        s.chargeLimit = 80; s.automaticDischarge = true; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        func reading(off: Bool = false, charging: Bool = true) -> BatterySnapshot {
            BatterySnapshot(timestamp: fcT0, percent: 89, isPluggedIn: !off, isCharging: charging && !off,
                            amperageMA: off ? -2000 : (charging ? 3000 : 0), temperatureC: 37)
        }
        let paused = c.step(reading(), settings: s, now: fcT0, macOSChargingToFull: true)
        #expect(!paused.adapterEnabled && paused.mode == .heatPaused)
        var wrong: [String] = []
        for t in stride(from: 5.0, to: 300, by: 5) {
            let out = c.step(reading(off: true), settings: s, now: fcT0 + t, chargerHeldOff: true)
            if out.mode != .heatPaused { wrong.append("\(Int(t)) s, in the pause: \(out.reason)") }
        }
        for t in stride(from: 300.0, to: 600, by: 5) {
            let out = c.step(reading(charging: false), settings: s, now: fcT0 + t)
            if !out.adapterEnabled { wrong.append("\(Int(t)) s, the charger back: \(out.reason)") }
        }
        #expect(wrong.isEmpty, "\(wrong.count) readings, the first at \(wrong.first ?? "")")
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
        let model = mac.launch(limit: prefs)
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

    /// A warm battery during macOS's full charge, with heat protection and automatic discharge on: the
    /// charger goes off for a 5-minute heat pause and comes back, and automatic discharge never takes over.
    @Test func aHeatPauseDuringItLastsFiveMinutesAndNoAutomaticDischargeFollows() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let (mac, model) = start(prefs, policy: WritePolicy(adapterControl: true))
        model.settings.automaticDischarge = true
        model.settings.heatProtectionEnabled = true
        model.settings.maxTemperatureC = 35
        mac.level.percent = 85
        mac.charging = true
        mac.amperageMA = 3000
        mac.run(90, model: model)
        #expect(model.macOSFullCharge.active && !mac.chargerOff, "macOS is charging past its limit")
        mac.temperatureC = 37
        var offSince: Date?, firstOffRun: TimeInterval?, modes: Set<ControlMode> = []
        mac.run(15 * 60, model: model) {
            mac.amperageMA = mac.chargerOff ? -2000 : 3000
            modes.insert(model.requested.mode)
            if mac.chargerOff, offSince == nil, firstOffRun == nil { offSince = mac.now }
            if !mac.chargerOff, let since = offSince { firstOffRun = mac.now.timeIntervalSince(since); offSince = nil }
        }
        #expect(modes.contains(.heatPaused))
        #expect(!modes.contains(.discharging), "\(modes)")
        #expect((firstOffRun ?? .infinity) <= 305, "the first pause kept the charger off for \(Int(firstOffRun ?? -1)) s")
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
