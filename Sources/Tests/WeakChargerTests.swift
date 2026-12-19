import Foundation
import Testing

private let w0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("Weak charger: the rule")
struct WeakChargerWatchTests {
    /// Readings every `step` seconds from `from` for `seconds`.
    func feed(_ w: inout WeakChargerWatch, watts: Double?, draw: Double?, from: TimeInterval, seconds: TimeInterval,
              step: TimeInterval = 5) -> Bool {
        var t = from
        while t <= from + seconds { w.update(adapterWatts: watts, systemPowerW: draw, now: w0 + t); t += step }
        return w.active
    }

    @Test func overdrawMustLastAMinuteBothWays() {
        var w = WeakChargerWatch()
        #expect(!feed(&w, watts: 30, draw: 40, from: 0, seconds: 55))
        #expect(feed(&w, watts: 30, draw: 40, from: 60, seconds: 0))
        #expect(w.ratedWatts == 30)
        #expect(feed(&w, watts: 30, draw: 20, from: 65, seconds: 55), "a lull under a minute doesn't clear it")
        #expect(!feed(&w, watts: 30, draw: 20, from: 125, seconds: 0))
        #expect(w.ratedWatts == nil)
    }

    @Test func aSpikeDoesntWarnAndAGapRestartsTheMinute() {
        var w = WeakChargerWatch()
        _ = feed(&w, watts: 30, draw: 40, from: 0, seconds: 40)
        _ = feed(&w, watts: 30, draw: 20, from: 45, seconds: 0)       // one reading back under
        #expect(!feed(&w, watts: 30, draw: 40, from: 50, seconds: 55), "the run started again at 50 s")
        var g = WeakChargerWatch()
        _ = feed(&g, watts: 30, draw: 40, from: 0, seconds: 40)
        #expect(!feed(&g, watts: 30, draw: 40, from: 100, seconds: 0), "a 60 s gap (sleep) breaks the run")
        var c = WeakChargerWatch()
        _ = feed(&c, watts: 30, draw: 40, from: 0, seconds: 40)
        #expect(feed(&c, watts: 30, draw: 40, from: -30, seconds: 60), "a clock that steps back starts the minute again, from there")
    }

    @Test func unpluggingOrAMissingReadingNeverWarns() {
        var w = WeakChargerWatch()
        _ = feed(&w, watts: 30, draw: 40, from: 0, seconds: 60)
        #expect(w.active)
        #expect(!feed(&w, watts: nil, draw: 40, from: 65, seconds: 0), "unplugged (or held off): cleared at once")
        #expect(!feed(&w, watts: 30, draw: nil, from: 70, seconds: 120), "no draw reported: never warns")
        var d = WeakChargerWatch()
        _ = feed(&d, watts: 30, draw: 40, from: 0, seconds: 60)
        #expect(!feed(&d, watts: 30, draw: nil, from: 65, seconds: 60), "a draw that stops being reported clears it after a minute")
        #expect(!feed(&w, watts: 0, draw: 40, from: 200, seconds: 120), "a zero rating isn't a rating")
    }

    /// E10: swapping chargers between readings, or a sleep, never leaves the old warning naming the new one.
    @Test func aDifferentChargerOrALongGapStartsOver() {
        var w = WeakChargerWatch()
        #expect(feed(&w, watts: 30, draw: 40, from: 0, seconds: 60))
        #expect(!feed(&w, watts: 96, draw: 40, from: 65, seconds: 0), "a 96 W charger: the 30 W warning goes")
        #expect(w.ratedWatts == nil)
        #expect(!feed(&w, watts: 30, draw: 40, from: 70, seconds: 55), "back on the 30 W one: a fresh minute")
        #expect(feed(&w, watts: 30, draw: 40, from: 130, seconds: 0))
        #expect(!feed(&w, watts: 30, draw: 40, from: 400, seconds: 0), "after a sleep-length gap it confirms again")
        #expect(feed(&w, watts: 30, draw: 40, from: 405, seconds: 60))
    }

    @Test func theNoticeNamesTheRatingOnly() {
        #expect(WeakChargerWatch.notice(watts: 29.6).hasPrefix("This charger is rated 30 W, less than the Mac is drawing."))
    }
}

@Suite("Weak charger: the simulator")
struct WeakChargerSimulatorTests {
    @Test func theMacsDrawComesFirst() {
        var b = SimulatedBattery(charge: 50, pluggedIn: true)
        b.adapterW = 5; b.systemLoadW = 9
        b.apply(ControlOutput(allowCharging: true, adapterEnabled: true, mode: .charging, reason: ""))
        let s = b.snapshot(at: w0)
        #expect(!s.isCharging && s.amperageMA < 0, "a 5 W charger can't charge a 9 W Mac")
        #expect(s.adapterInputW == 5 && b.chargerTooWeak)
        b.advance(seconds: 3600)
        #expect(b.charge < 50)
        b.adapterW = 67
        #expect(b.snapshot(at: w0).isCharging && !b.chargerTooWeak)
    }

    @Test func atTheLimitAWeakChargerStillDrains() {
        var b = SimulatedBattery(charge: 80, pluggedIn: true)
        b.adapterW = 5; b.systemLoadW = 9
        b.apply(ControlOutput(allowCharging: false, adapterEnabled: true, mode: .holding, reason: ""))
        b.advance(seconds: 3600)
        #expect(b.charge < 80 - 4)
    }
}

@Suite("Weak charger: the app model")
@MainActor
struct WeakChargerAppTests {
    func launch(_ mac: FakeMac, port: FakeNotificationPort? = nil) -> AppModel {
        var hooks = mac.hooks
        hooks.notifier = port
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return model
    }

    @Test func warnsAfterAMinuteAndNotifiesOnce() {
        let mac = FakeMac(); mac.adapterWatts = 30; mac.systemPowerW = 45
        let port = FakeNotificationPort()
        let model = launch(mac, port: port)
        mac.run(50, model: model)
        #expect(model.warnings.isEmpty)
        mac.run(20, model: model)
        #expect(model.warnings == [WeakChargerWatch.notice(watts: 30)])
        #expect(port.posted.map(\.kind) == [.weakCharger])
        mac.run(600, model: model)
        #expect(port.posted.count == 1)
        mac.cablePluggedIn = false
        mac.run(5, model: model)
        #expect(model.warnings.isEmpty, "unplugged: gone at once")
    }

    @Test func notWhilePlateauHoldsTheChargerOff() {
        let mac = FakeMac(); mac.adapterWatts = 30; mac.systemPowerW = 45
        mac.reportsPluggedWhileChargerOff = true   // the charger's rating still shows: Plateau's own state must decide
        let model = launch(mac)
        mac.run(10, model: model)
        model.startDischarge(to: 77)
        mac.run(120, model: model)
        #expect(mac.chargerOff, "the discharge switched the charger off")
        #expect(model.warnings.isEmpty, "a charger Plateau switched off isn't weak")
    }

    @Test func leavingTheSimulatorStartsTheWatchOver() {
        let mac = FakeMac(); mac.adapterWatts = 30; mac.systemPowerW = 45
        let model = launch(mac)
        model.simulation = true
        model.sim.adapterW = 5
        mac.run(70, model: model)
        #expect(!model.warnings.isEmpty, "the pretend 5 W charger is too weak")
        model.simulation = false
        mac.run(5, model: model)
        #expect(model.warnings.isEmpty, "the real charger gets its own minute")
        mac.run(60, model: model)
        #expect(model.warnings == [WeakChargerWatch.notice(watts: 30)])
    }
}
