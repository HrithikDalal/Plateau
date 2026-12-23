import Foundation
import Testing

// Pause charging, and heat protection that holds macOS's Charge Limit at the charge instead of switching
// the charger off. The rules first (ChargeController), then the app and the helper together.

private let p0 = Date(timeIntervalSince1970: 1_800_000_000)

private func reading(_ pct: Int, plugged: Bool = true, temp: Double? = 30, charging: Bool = true) -> BatterySnapshot {
    BatterySnapshot(timestamp: p0, percent: pct, isPluggedIn: plugged, isCharging: charging && plugged,
                    fullyCharged: false, amperageMA: !plugged ? -2000 : charging ? 3000 : 0, temperatureC: temp)
}

private func settings(limit: Int = 80, heat: Bool = false) -> ChargeSettings {
    var s = ChargeSettings()
    s.chargeLimit = limit; s.heatProtectionEnabled = heat; s.maxTemperatureC = 35
    return s
}

@Suite("Pause charging: the rules")
struct ChargingPauseRuleTests {
    /// Charging, macOS takes a new limit only at the next percent: the pause is set there, one above.
    @Test func thePauseLevelIsTheChargeOrOneAboveWhileCharging() {
        typealias L = ChargeController.PauseLevel
        #expect(ChargeController.pauseLevel(percent: 60, charging: true, limit: 80) == L.at(61))
        #expect(ChargeController.pauseLevel(percent: 60, charging: false, limit: 80) == L.at(60))
        #expect(ChargeController.pauseLevel(percent: 49, charging: true, limit: 80) == L.at(50), "50% is the lowest limit macOS takes")
        #expect(ChargeController.pauseLevel(percent: 48, charging: true, limit: 80) == L.tooLow)
        #expect(ChargeController.pauseLevel(percent: 49, charging: false, limit: 80) == L.tooLow)
        for p in [79, 80, 85] {
            #expect(ChargeController.pauseLevel(percent: p, charging: true, limit: 80) == L.limitStopsIt, "\(p)%")
            #expect(ChargeController.pauseLevel(percent: p, charging: false, limit: 80) == L.limitStopsIt, "\(p)%")
        }
    }

    @Test func aPauseHoldsOneValueUntilItsResumed() {
        var c = ChargeController(); let s = settings()
        c.startPause(at: 61)
        for (i, pct) in [60, 60, 61, 61, 60].enumerated() {
            let out = c.step(reading(pct, charging: pct == 60 && i < 2), settings: s, now: p0 + Double(i * 60))
            #expect(!out.allowCharging && out.adapterEnabled && out.mode == .pausedByUser)
            #expect(out.limitHold == 61, "the value doesn't follow the charge")
        }
        c.stopPause()
        let out = c.step(reading(61), settings: s, now: p0 + 400)
        #expect(out.allowCharging && out.limitHold == nil && out.mode == .charging)
    }

    @Test func aPauseEndsOnUnplugAndWithAnythingElseThatIsStarted() throws {
        let s = settings()
        var c = ChargeController()
        c.startPause(at: 61)
        _ = c.step(reading(60, plugged: false), settings: s, now: p0)
        #expect(c.pausedAt == nil, "unplugged")
        c.startPause(at: 61); c.startTopUp()
        #expect(c.pausedAt == nil, "Top up")
        c.startPause(at: 61); c.startCalibration(now: p0)
        #expect(c.pausedAt == nil, "calibration")
        c = ChargeController()
        c.startPause(at: 61); try c.startDischarge(to: 55, current: reading(60))
        #expect(c.pausedAt == nil, "discharge")
        c = ChargeController()
        c.startPause(at: 61)
        let out = c.step(reading(61, charging: false), settings: settings(limit: 60), now: p0)
        #expect(c.pausedAt == nil && out.limitHold == nil, "the new limit already stops it")
    }

    /// A Top up can be paused: it goes on to 100% when resumed.
    @Test func pausingDuringTopUpKeepsTheTopUp() {
        var c = ChargeController(); let s = settings()
        c.startTopUp(); c.startPause(at: 91)
        #expect(c.step(reading(90), settings: s, now: p0).limitHold == 91, "above your limit, under the Top up's 100%")
        #expect(c.topUpActive)
        c.stopPause()
        #expect(c.step(reading(91), settings: s, now: p0 + 60).mode == .topUp)
    }

    @Test func aSavedStateFromBeforePausesStillLoadsAndAPauseIsSaved() throws {
        let old = #"{"heat":{"phase":{"idle":{}},"window":300},"macOSLimitLiftedFrom":80,"sleepPending":false,"topUpActive":true}"#
        let c = try JSONDecoder().decode(ChargeController.self, from: Data(old.utf8))
        #expect(c.macOSLimitLiftedFrom == 80 && c.macOSLimitLiftedTo == nil && c.pausedAt == nil && c.topUpActive)
        var p = ChargeController(); p.startPause(at: 61); p.macOSLimitLiftedFrom = 80; p.macOSLimitLiftedTo = 61
        #expect(try JSONDecoder().decode(ChargeController.self, from: JSONEncoder().encode(p)) == p)
    }
}

@Suite("Heat protection on macOS's limit: the rules")
struct HeatHoldRuleTests {
    private func step(_ c: inout ChargeController, _ r: BatterySnapshot, _ s: ChargeSettings, _ after: TimeInterval,
                      hold: Bool = true, charger: Bool = true, toFull: Bool = false) -> ControlOutput {
        c.step(r, settings: s, now: p0 + after, macOSChargingToFull: toFull, canHoldLimit: hold, canSwitchCharger: charger)
    }

    @Test func itHoldsTheLimitAndLeavesTheChargerOn() {
        var c = ChargeController()
        let out = step(&c, reading(60, temp: 36), settings(heat: true), 0)
        #expect(out.adapterEnabled && !out.allowCharging && out.mode == .heatPaused && out.limitHold == 61)
        #expect(out.reason == "Battery at 36.0 °C is above 35 °C: charging is paused until it cools")
    }

    /// Hot for 20 minutes: one pause at one value, not one every five minutes a little higher.
    @Test func itStaysPausedWhileTheBatteryIsHot() {
        var c = ChargeController(); let s = settings(heat: true)
        #expect(step(&c, reading(60, temp: 37), s, 0).limitHold == 61)
        for minute in 1...20 {
            #expect(step(&c, reading(61, temp: 37, charging: false), s, Double(minute * 60)).limitHold == 61, "minute \(minute)")
        }
        let cooled = step(&c, reading(61, temp: 33, charging: false), s, 26 * 60)
        #expect(cooled.limitHold == nil && cooled.allowCharging)
        #expect(step(&c, reading(62, temp: 37), s, 28 * 60).limitHold == nil, "at least five minutes of charging first")
        #expect(step(&c, reading(63, temp: 37), s, 32 * 60).limitHold == 64)
    }

    @Test func aBatteryThatCoolsStaysPausedForFiveMinutes() {
        var c = ChargeController(); let s = settings(heat: true)
        _ = step(&c, reading(60, temp: 36), s, 0)
        let out = step(&c, reading(60, temp: 33), s, 120)
        #expect(out.limitHold == 61)
        #expect(out.reason == "Battery was above 35 °C: charging is paused for at least 5 minutes")
        #expect(step(&c, reading(61, temp: 33, charging: false), s, 301).limitHold == nil)
    }

    @Test func nothingChargingMeansNoPause() {
        var c = ChargeController()
        #expect(step(&c, reading(60, temp: 40, charging: false), settings(heat: true), 0).limitHold == nil)
    }

    @Test func aPercentFromTheLimitTheLimitStopsIt() {
        for p in [79, 80, 82] {
            var c = ChargeController()
            let out = step(&c, reading(p, temp: 40), settings(heat: true), 0)
            #expect(out.limitHold == nil && out.adapterEnabled, "\(p)%: and the charger isn't switched off for it")
        }
    }

    /// Under 50% macOS takes no limit, and past its own limit it isn't following it: the charger switch.
    @Test func theChargerSwitchCoversWhatTheLimitCant() {
        var low = ChargeController()
        #expect(!step(&low, reading(40, temp: 36), settings(heat: true), 0).adapterEnabled)
        var past = ChargeController()
        #expect(!step(&past, reading(85, temp: 36), settings(heat: true), 0, toFull: true).adapterEnabled)
        var noSwitch = ChargeController()
        let out = step(&noSwitch, reading(40, temp: 36), settings(heat: true), 0, charger: false)
        #expect(out.adapterEnabled && out.mode == .charging, "nothing can pause it here")
        var noLimit = ChargeController()
        #expect(!step(&noLimit, reading(60, temp: 36), settings(heat: true), 0, hold: false).adapterEnabled)
    }

    /// macOS keeps its limit while the Mac sleeps, with nothing awake to put it back: the pause ends first.
    @Test func itEndsBeforeSleep() {
        var c = ChargeController(); let s = settings(heat: true)
        _ = step(&c, reading(60, temp: 37), s, 0)
        c.sleepPending = true
        let out = step(&c, reading(61, temp: 37, charging: false), s, 60)
        #expect(out.limitHold == nil && out.adapterEnabled)
    }

    @Test func switchingItOffEndsThePauseAndResumingAPauseDoesntRestartIt() {
        var c = ChargeController(); let s = settings(heat: true)
        _ = step(&c, reading(60, temp: 37), s, 0)
        #expect(step(&c, reading(61, temp: 37, charging: false), settings(), 60).limitHold == nil)
        var d = ChargeController()
        _ = step(&d, reading(60, temp: 37), s, 0)
        d.startPause(at: 61)
        #expect(step(&d, reading(61, temp: 37, charging: false), s, 600).mode == .pausedByUser)
        d.stopPause()
        #expect(step(&d, reading(61, temp: 33, charging: false), s, 660).limitHold == nil)
    }

    @Test func aHoldMacOSDoesntTakeEndsWithAChargingWindow() {
        var c = ChargeController(); let s = settings(heat: true)
        _ = step(&c, reading(60, temp: 37), s, 0)
        c.endHolds(now: p0 + 60)
        #expect(step(&c, reading(61, temp: 37), s, 120).limitHold == nil)
        #expect(step(&c, reading(66, temp: 37), s, 400).limitHold == 67)
    }
}
