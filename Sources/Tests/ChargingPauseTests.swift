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

    /// Hot for 20 minutes: one pause at one value, not one every five minutes a little higher, nor one that
    /// follows the battery down while it rests under macOS's limit.
    @Test func itStaysPausedWhileTheBatteryIsHot() {
        var c = ChargeController(); let s = settings(heat: true)
        #expect(step(&c, reading(60, temp: 37), s, 0).limitHold == 61)
        for minute in 1...20 {
            #expect(step(&c, reading(minute < 10 ? 61 : 59, temp: 37, charging: false), s, Double(minute * 60)).limitHold == 61, "minute \(minute)")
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
        // It has ended, so waking up warm charges for its five minutes first, on either way of pausing.
        c.sleepPending = false
        let awake = step(&c, reading(61, temp: 37), s, 90)
        #expect(awake.limitHold == nil && awake.adapterEnabled && awake.mode == .charging)
        #expect(step(&c, reading(63, temp: 37), s, 400).limitHold == 64)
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

    /// Resuming within the five minutes a heat pause lasts: charging starts, it doesn't stay paused for them.
    @Test func resumingAPauseTakenOverFromHeatProtectionCharges() {
        var c = ChargeController(); let s = settings(heat: true)
        _ = step(&c, reading(60, temp: 37), s, 0)
        c.startPause(at: 61)
        _ = step(&c, reading(61, temp: 33, charging: false), s, 60)
        c.stopPause()
        let out = step(&c, reading(61, temp: 33, charging: false), s, 120)
        #expect(out.limitHold == nil && out.allowCharging && out.adapterEnabled)
    }

    /// The limit can't be held any more: that pause ends. The charger isn't switched off on top of a limit
    /// that may still be there.
    @Test func aHoldThatCantGoOnDoesntSwitchTheChargerOff() {
        var c = ChargeController(); let s = settings(heat: true)
        #expect(step(&c, reading(60, temp: 37), s, 0).limitHold == 61)
        let out = step(&c, reading(60, temp: 37), s, 60, hold: false)
        #expect(out.limitHold == nil && out.adapterEnabled)
    }

    @Test func aHoldMacOSDoesntTakeEndsWithAChargingWindow() {
        var c = ChargeController(); let s = settings(heat: true)
        _ = step(&c, reading(60, temp: 37), s, 0)
        c.endHolds(now: p0 + 60)
        #expect(step(&c, reading(61, temp: 37), s, 120).limitHold == nil)
        #expect(step(&c, reading(66, temp: 37), s, 400).limitHold == 67)
    }
}

// MARK: - The app and the helper together

/// A Mac whose macOS takes a new limit only at the next percent while it charges, as this one does.
@MainActor
final class PausingMac {
    let prefs: FakeMacOSLimit
    let mac: FakeMac
    let hooks: AppHooks
    /// Between the app and the helper: loses, delays or refuses what a test asks it to.
    let gate = Gate()
    let storage = AppModel.Storage(defaults: MemoryStateStore(), historyDirectory: FileManager.default.temporaryDirectory
        .appendingPathComponent("plateau-pause-\(UUID().uuidString)", isDirectory: true))
    var model: AppModel

    init(limit: Int = 80, percent: Int = 60, policy: WritePolicy = WritePolicy(adapterControl: true, macOSChargeLimit: true)) {
        prefs = FakeMacOSLimit(state: 1, limit: limit)
        mac = FakeMac(policy: policy, macOSLimit: prefs)
        var h = mac.hooks
        h.readSystemLimit = { [prefs, gate] in gate.pmsetFails ? SystemChargeLimit(.unknown("pmset timed out")) : prefs.limitReading }
        let send = h.sendToHelper
        h.sendToHelper = { [gate] req, done in gate.pass(req, done, send) }
        hooks = h
        mac.level.percent = percent
        mac.charging = true; mac.amperageMA = 3000; mac.temperatureC = 30
        prefs.defersWhile = { [unowned mac] in mac.charging && mac.cablePluggedIn }
        model = AppModel(launchMode: .normal, persist: true, hooks: h, storage: storage)
        model.start()
        run(5)
    }

    func run(_ seconds: TimeInterval) { mac.run(seconds, model: model) }

    /// The battery's percentage changes: macOS takes what was waiting, and charges only under its limit.
    func reach(_ percent: Int) {
        mac.level.percent = percent
        prefs.registerPending()
        let on = percent < (prefs.reported ?? 100)
        mac.charging = on; mac.amperageMA = on ? 3000 : 0
    }

    private var sinceStep: TimeInterval = 0

    /// Lets the battery follow the limit macOS reports, 1% every 150 s, as time passes.
    func charge(_ seconds: TimeInterval, _ each: (() -> Void)? = nil) {
        mac.run(seconds, model: model) { [self] in physics(); each?() }
    }

    func physics() {
        let plugged = mac.cablePluggedIn && !mac.chargerOff
        sinceStep += 5
        if sinceStep >= 150, let p = mac.level.percent {
            sinceStep = 0
            let limit = prefs.reported ?? 100
            if !plugged || p > limit { mac.level.percent = max(20, p - 1) } else if p < limit { mac.level.percent = min(100, p + 1) }
            prefs.registerPending()
        }
        let on = plugged && (mac.level.percent ?? 0) < (prefs.reported ?? 100)
        if mac.charging && !on { prefs.registerPending() }
        mac.charging = on
        mac.amperageMA = !plugged ? -2000 : on ? 3000 : 0
    }

    func makeHot() { model.settings.heatProtectionEnabled = true; model.settings.maxTemperatureC = 35; mac.temperatureC = 37 }

    func relaunch() {
        model = AppModel(launchMode: .normal, persist: true, hooks: hooks, storage: storage)
        model.start()
    }
}

@Suite("Pause charging: the app and the helper")
@MainActor
struct ChargingPauseAppTests {
    @Test func aPauseHoldsTheLimitAndResumePutsYoursBack() {
        let m = PausingMac(), model = m.model
        #expect(model.pauseBlocker == nil)
        #expect(model.startPause() == nil)
        #expect(m.prefs.values == MCLValues(featureState: 1, limit: 61))
        m.run(120)
        #expect(m.prefs.writes.count == 1, "sent once, not again at every reading")
        #expect(model.limitInForce == 80 && model.settings.chargeLimit == 80, "your limit is still yours")
        // Still charging until the percentage changes: said as that, not as "Not enforced".
        #expect(model.isEnforced && model.statusTitle == "Charging")
        #expect(model.reasonLine == "Charging pauses at 61%")
        #expect(model.notices == ["Charging pauses when the battery's percentage next changes, usually within a few minutes: macOS doesn't change its limit mid-charge."])
        m.reach(61); m.run(60)
        #expect(model.isEnforced && model.statusTitle == "Charging paused")
        #expect(model.reasonLine == "Paused until you resume, unplug or quit")
        #expect(model.notices.isEmpty && model.lastActionMessage == nil)
        #expect(!m.mac.chargerOff, "the Mac stays on the charger")
        #expect(model.macOSLimitChangedByPlateau && !model.canUndoLimitChange, "Resume is the way back from a pause")
        #expect(model.pauseHint == nil)
        model.stopPause()
        #expect(m.prefs.values.limit == 80 && model.controller.macOSLimitLiftedFrom == nil)
        m.run(10)
        #expect(m.prefs.writes.count == 2 && model.requested.mode == .charging && model.limitInForce == 80)
    }

    @Test func resumingBeforeMacOSTookThePauseLeavesTheLimitAsItWas() {
        let m = PausingMac()
        m.model.startPause()
        m.run(5)
        m.model.stopPause()
        #expect(m.prefs.values.limit == 80)
        m.reach(61); m.run(60)
        #expect(m.prefs.reported == 80 && m.mac.charging && m.model.lastActionMessage == nil)
    }

    /// The pause can equal the limit macOS had before Plateau's first change, which clears the helper's record.
    @Test func aPauseOnTheLimitMacOSHadBeforePlateauStillEnds() {
        let m = PausingMac(limit: 77, percent: 70)
        m.model.setLimit(90)
        m.reach(76); m.run(10)
        m.model.startPause()
        #expect(m.prefs.values.limit == 77)
        m.reach(77); m.run(30)
        m.model.stopPause()
        m.run(10)
        #expect(m.prefs.values.limit == 90 && m.model.controller.macOSLimitLiftedFrom == nil)
    }

    /// Your limit goes back through the helper, so it isn't replaced or removed under a pause.
    @Test func theHelperIsntChangedWhileAPauseHoldsTheLimit() {
        let m = PausingMac(), model = m.model
        #expect(model.pauseHelperBlocker == nil)
        model.startPause()
        #expect(model.pauseHelperBlocker == "Resume charging first: your limit goes back through the helper.")
        #expect(model.pauseTitle == "Charging pauses at 61%")
        m.reach(61); m.run(60)
        #expect(model.pauseTitle == "Charging paused at 61%")
        #expect(model.pauseDetail.contains("Your 80% limit comes back when you resume"))
        model.stopPause(); m.run(10)
        #expect(model.pauseHelperBlocker == nil && model.pauseTitle == "Pause charging")
        // A helper that can't put it back anyway (stopped, or another version) must stay replaceable.
        model.startPause()
        m.mac.helperProtocol = HelperIPC.protocolVersion - 1
        m.run(60)   // the next reply names it
        #expect(model.pauseHelperBlocker == nil)
    }

    @Test func heatProtectionSaysWhichWayItWorksHere() {
        let limit = PausingMac().model.heatDetail
        #expect(limit.contains("holding macOS's Charge Limit") && limit.contains("Under 50%, it switches the charger off"))
        let only = PausingMac(policy: WritePolicy(macOSChargeLimit: true))
        #expect(only.model.heatDetail.contains("holding macOS's Charge Limit") && !only.model.heatDetail.contains("charger off"))
        let switchOnly = PausingMac(policy: WritePolicy(adapterControl: true))
        #expect(switchOnly.model.heatDetail.contains("by switching the charger off for 5 minutes at a time"))
    }

    /// While a setup check runs the helper changes nothing. Hot then, the pause starts once it's over, at the
    /// charge the battery has by that time: one fixed earlier would run the battery down to it.
    @Test func heatDuringASetupCheckPausesAfterItAtTheChargeThen() {
        let m = PausingMac(policy: WritePolicy(macOSChargeLimit: true))
        m.mac.setupStatus = SetupStatus(running: RunningCheck(feature: .powerMode, startedAt: m.mac.now))
        m.run(40)
        m.model.settings.heatProtectionEnabled = true; m.model.settings.maxTemperatureC = 35; m.mac.temperatureC = 37
        m.run(60)
        #expect(m.model.pauseBlocker?.short == "Checking" && m.model.controller.heatHoldAt == nil)
        m.reach(64); m.run(60)
        m.mac.setupStatus?.running = nil
        m.run(60)
        #expect(m.model.controller.heatHoldAt == 65 && m.prefs.values.limit == 65)
    }

    @Test func unpluggingEndsItAndPutsTheLimitBack() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(10)
        m.mac.cablePluggedIn = false; m.mac.amperageMA = -1000
        m.run(10)
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 80)
    }

    @Test func quittingPutsTheLimitBackAndEndsThePause() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(10)
        m.model.shutdown()
        #expect(m.prefs.values.limit == 80)
        m.relaunch(); m.run(10)
        #expect(m.model.controller.pausedAt == nil && m.model.controller.macOSLimitLiftedFrom == nil && m.prefs.values.limit == 80)
    }

    /// A crash puts nothing back (the helper leaves macOS's limit alone): the next launch does.
    @Test func afterACrashTheNextLaunchPutsTheLimitBack() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(10)
        #expect(m.prefs.values.limit == 61)
        m.relaunch(); m.run(10)
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 80)
        #expect(m.model.controller.macOSLimitLiftedFrom == nil)
    }

    @Test func aPauseMacOSNeverTakesEndsAndSaysSo() {
        let m = PausingMac()
        m.prefs.dropsPending = true
        m.model.startPause()
        m.run(60)
        m.reach(61); m.run(180)
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 80)
        #expect(m.model.lastActionMessage == "Charging isn't paused: macOS didn't hold the limit at 61%. Your 80% limit comes back.")
    }

    @Test func aLimitChangedElsewhereDuringAPauseStays() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(10)
        m.prefs.values = MCLValues(featureState: 1, limit: 90); m.prefs.reported = 90      // System Settings
        m.run(70)
        #expect(m.model.controller.pausedAt == nil && m.model.controller.macOSLimitLiftedFrom == nil)
        #expect(m.prefs.values.limit == 90)
        #expect(m.model.lastActionMessage?.contains("changed to 90%") == true)
    }

    @Test func aRefusedPauseSaysSo() {
        let m = PausingMac()
        m.prefs.failWrites = true
        m.model.startPause()
        #expect(m.model.controller.pausedAt == nil && m.model.controller.macOSLimitLiftedFrom == nil)
        #expect(m.model.lastActionMessage == "Charging wasn't paused: macOS's Charge Limit couldn't be changed.")
        m.run(60)
        #expect(m.prefs.writes.isEmpty)
    }

    @Test func aMomentWithoutTheHelperDoesntEndAPause() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        m.mac.helperDown = true; m.run(40)
        m.mac.helperDown = false; m.run(40)
        #expect(m.model.controller.pausedAt == 61 && m.prefs.values.limit == 61 && m.model.limitInForce == 80)
    }

    @Test func aLimitChosenDuringAPauseIsTheOneThatComesBack() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(10)
        m.model.setLimit(90); m.model.tick()
        #expect(m.prefs.values.limit == 61 && m.model.controller.pausedAt == 61)
        m.model.stopPause()
        #expect(m.prefs.values.limit == 90)
        m.run(10)
        m.reach(66); m.run(5)
        m.model.startPause(); m.reach(67); m.run(10)
        m.model.setLimit(60); m.model.tick()
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 60, "under the pause: that limit stops the charge now")
    }

    @Test func pausingATopUpAndGoingOn() {
        let m = PausingMac(percent: 85)
        m.mac.charging = false; m.mac.amperageMA = 0
        m.model.startTopUp()
        #expect(m.prefs.values.limit == 100)
        m.reach(90); m.run(10)
        #expect(m.model.startPause() == nil && m.prefs.values.limit == 91)
        m.reach(91); m.run(10)
        #expect(m.model.controller.topUpActive && m.model.requested.mode == .pausedByUser)
        m.model.stopPause()
        #expect(m.prefs.values.limit == 100 && m.model.controller.macOSLimitLiftedFrom == 80)
        m.model.stopTopUp()
        #expect(m.prefs.values.limit == 80)
    }

    /// As above, with the pause on the limit macOS had before Plateau's first change.
    @Test func aTopUpPausedOnTheOriginalLimitGoesOn() {
        let m = PausingMac(limit: 77, percent: 70)
        m.model.setLimit(90)
        m.model.startTopUp()
        m.reach(76); m.run(10)
        m.model.startPause()
        m.reach(77); m.run(10)
        #expect(m.prefs.values.limit == 77)
        m.model.stopPause(); m.run(10)
        #expect(m.prefs.values.limit == 100 && m.model.controller.topUpActive && m.model.controller.macOSLimitLiftedFrom == 90)
        m.model.stopTopUp(); m.run(10)
        #expect(m.prefs.values.limit == 90)
    }

    @Test func whyItCantPause() {
        func why(_ m: PausingMac) -> String? { m.model.pauseBlocker?.short }
        #expect(why(PausingMac(percent: 40)) == "Under 50%")
        #expect(why(PausingMac(percent: 80)) == "At the limit")
        #expect(why(PausingMac(percent: 79)) == "At the limit")
        let above = PausingMac(percent: 86)     // macOS running the battery down to its limit
        above.mac.charging = false; above.mac.amperageMA = -2000; above.run(5)
        #expect(why(above) == "Above the limit")
        #expect(why(PausingMac(policy: WritePolicy(adapterControl: true))) != nil)
        let m = PausingMac()
        m.mac.cablePluggedIn = false; m.run(5)
        #expect(why(m) == "Plug in first")
        m.mac.cablePluggedIn = true; m.run(5)
        m.model.startCalibration(); m.run(5)
        #expect(why(m) == "Calibrating")
        let d = PausingMac(percent: 70)
        #expect(d.model.startDischarge(to: 60) == nil); d.run(5)
        #expect(why(d) == "Discharging")
        #expect(d.model.startPause() == d.model.pauseBlocker?.full && d.model.controller.pausedAt == nil)
    }

    @Test func aBatteryThatCantBeReadEndsAPause() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(10)
        m.mac.batteryUnreadable = true
        m.run(60)
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 80)
        #expect(m.model.lastActionMessage?.contains("the pause") == true)
    }

    @Test func theMenuTheLinksAndTheScheduleUseTheSamePause() throws {
        let m = PausingMac(), model = m.model
        #expect(model.quickItems.contains(AppModel.QuickItem(title: "Pause charging", action: .pause)))
        model.run(.pause)
        #expect(model.controller.pausedAt == 61)
        #expect(model.quickItems.contains(AppModel.QuickItem(title: "Resume charging", action: .resume)))
        model.run(.resume)
        #expect(model.controller.pausedAt == nil)
        var asked: [String] = []
        model.confirmLink = { asked.append($0); return true }
        model.handle(url: try #require(URL(string: "plateau://pause")))
        #expect(model.controller.pausedAt == 61 && asked == ["Pause charging until you resume it, unplug or quit Plateau"])
        model.handle(url: try #require(URL(string: "plateau://resume")))
        #expect(model.controller.pausedAt == nil && asked.count == 1, "going back to normal isn't asked about")
        var logged: String?
        #expect(model.perform(.pauseCharging) { logged = $0 } == AppModel.sentToHelperOutcome && model.controller.pausedAt == 61)
        #expect(logged == "Done", "logged as done by the helper's answer")
        #expect(model.scheduleHint(for: .pauseCharging) == "Charging stays paused until you resume it, unplug or quit Plateau.")
        model.stopPause()
        m.mac.level.percent = 40; m.run(5)
        #expect(model.perform(.pauseCharging).hasPrefix("Skipped: "))
        model.handle(url: try #require(URL(string: "plateau://pause")))
        #expect(asked.count == 1 && model.lastActionMessage?.hasPrefix("Charging wasn't paused: ") == true, "said at once, not after asking")
    }

    @Test func setupChecksAndHelperChangesWaitForAPause() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(10)
        #expect(m.model.macOSLimitLiftInUse)
        #expect(AppModel.checkWaitsForMacOSLimit.contains("pause"))
    }

    @Test func theSimulatorPausesItsOwnBattery() {
        let model = AppModel(launchMode: .simulationOnly, persist: false)
        model.sim = SimulatedBattery(charge: 60, pluggedIn: true)
        model.tick()
        #expect(model.startPause() == nil)
        let at = model.sim.charge
        for _ in 0..<10 { model.tick() }
        #expect(model.sim.charge <= at && model.statusTitle == "Charging paused" && model.notices.isEmpty)
        model.stopPause()
        for _ in 0..<5 { model.tick() }
        #expect(model.sim.charge > at)
    }
}

@Suite("Heat protection on macOS's limit: the app and the helper")
@MainActor
struct HeatHoldAppTests {
    private func warm(_ m: PausingMac) {
        m.model.settings.heatProtectionEnabled = true
        m.model.settings.maxTemperatureC = 35
        m.mac.temperatureC = 37
    }

    @Test func aWarmBatteryHoldsTheLimitWithTheChargerOnAndCoolingPutsItBack() {
        let m = PausingMac()
        warm(m); m.run(10)
        #expect(!m.mac.chargerOff && m.prefs.values.limit == 61 && m.model.requested.mode == .heatPaused)
        m.reach(61); m.run(900)
        #expect(m.prefs.writes.count == 1, "hot for 15 minutes: one pause")
        #expect(m.model.isEnforced && m.model.statusTitle == "Too warm, paused" && m.model.notices.isEmpty)
        #expect(m.model.pauseHint == "Until you resume", "what Pause adds to a heat pause")
        m.mac.temperatureC = 32; m.run(310)
        #expect(m.prefs.values.limit == 80 && m.model.controller.macOSLimitLiftedFrom == nil)
    }

    /// macOS would keep the held limit all night, with nothing awake to put it back.
    @Test func sleepPutsTheLimitBackFirst() {
        let m = PausingMac()
        warm(m); m.run(10); m.reach(61); m.run(10)
        m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 80 && m.model.controller.macOSLimitLiftedFrom == nil)
        m.mac.now += 3600
        m.model.systemDidWake(); m.run(10)
        #expect(m.model.limitInForce == 80)
    }

    /// A pause you asked for stays through sleep.
    @Test func sleepKeepsAPauseYouAskedFor() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(10)
        m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 61)
        m.model.systemDidWake(); m.run(10)
        #expect(m.model.controller.pausedAt == 61)
    }

    @Test func theLimitCheckAloneIsEnough() {
        let m = PausingMac(policy: WritePolicy(macOSChargeLimit: true))
        #expect(m.model.canUse(.heatProtection))
        warm(m); m.run(10)
        #expect(m.prefs.values.limit == 61)
        let low = PausingMac(percent: 40, policy: WritePolicy(macOSChargeLimit: true))
        warm(low); low.run(10)
        #expect(!low.mac.chargerOff && low.prefs.writes.isEmpty && low.model.requested.mode == .charging)
    }

    @Test func duringATopUpItGoesBackTo100() {
        let m = PausingMac()
        m.model.startTopUp(); m.reach(61); m.run(10)
        warm(m); m.run(10)
        #expect(m.prefs.values.limit == 62)
        m.reach(62); m.mac.temperatureC = 30; m.run(310)
        #expect(m.prefs.values.limit == 100 && m.model.controller.topUpActive)
        m.model.stopTopUp()
        #expect(m.prefs.values.limit == 80)
    }
}
