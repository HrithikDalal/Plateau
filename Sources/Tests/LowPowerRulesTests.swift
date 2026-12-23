import Foundation
import Testing

/// Automatic Low Power Mode rules. Pure logic: nothing here switches Low Power Mode.
@Suite("Low Power Mode rules")
struct LowPowerRulesTests {
    private func rules(charger: LowPowerRules.Action = .turnOff, battery: LowPowerRules.Action = .leave,
                       low: Int? = 20) -> LowPowerRules {
        var r = LowPowerRules()
        r.enabled = true; r.onCharger = charger; r.onBattery = battery; r.lowPercent = low
        return r
    }

    @Test func disabledRulesNeverSwitch() {
        var e = LowPowerRuleEngine()
        var r = rules(); r.enabled = false
        #expect(e.step(r, pluggedIn: false, percent: 5, current: false).isEmpty)
        #expect(e.lastSituation == nil)
    }

    @Test func actsOnlyWhenTheSituationChanges() {
        var e = LowPowerRuleEngine()
        let r = rules(charger: .turnOff, battery: .turnOn)
        #expect(e.step(r, pluggedIn: true, percent: 60, current: false).isEmpty, "first reading only records")
        #expect(e.step(r, pluggedIn: false, percent: 60, current: false) == [LowPowerChange(true, .battery)], "unplugged: turn on")
        // The user turns it off by hand while still on battery: left alone.
        #expect(e.step(r, pluggedIn: false, percent: 59, current: false).isEmpty)
        #expect(e.step(r, pluggedIn: true, percent: 59, current: false).isEmpty, "on the charger, already off")
        #expect(e.step(r, pluggedIn: false, percent: 59, current: false) == [LowPowerChange(true, .battery)], "unplugged again")
    }

    @Test func lowLevelTurnsItOnEvenWhenBatteryRuleLeavesIt() {
        var e = LowPowerRuleEngine()
        let r = rules(battery: .leave, low: 20)
        #expect(e.step(r, pluggedIn: false, percent: 40, current: false).isEmpty)
        #expect(e.step(r, pluggedIn: false, percent: 21, current: false).isEmpty)
        #expect(e.step(r, pluggedIn: false, percent: 20, current: false) == [LowPowerChange(true, .battery)])
        #expect(e.step(r, pluggedIn: false, percent: 19, current: true).isEmpty)
        #expect(e.step(r, pluggedIn: true, percent: 19, current: true) == [LowPowerChange(false, .battery), LowPowerChange(false, .charger)],
                "the battery's setting put back, then the charger rule")
    }

    @Test func firstReadingAfterLaunchOrEnablingLeavesAManualChoiceAlone() {
        var e = LowPowerRuleEngine()
        var r = rules(charger: .leave, battery: .turnOn)
        #expect(e.step(r, pluggedIn: false, percent: 60, current: false).isEmpty, "on battery at launch: left off")
        #expect(e.lastSituation == .battery)
        r.enabled = false
        #expect(e.step(r, pluggedIn: false, percent: 60, current: false).isEmpty)
        r.enabled = true
        #expect(e.step(r, pluggedIn: false, percent: 60, current: false).isEmpty, "turning the rules on isn't a change either")
        #expect(e.step(r, pluggedIn: false, percent: 20, current: false) == [LowPowerChange(true, .battery)], "reaching the low level is")
    }

    @Test func theLowRulesBatterySettingIsPutBackAtTheNextPlugIn() {
        // macOS keeps Low Power Mode per source: without this, the next unplug at 90% is still in it.
        var e = LowPowerRuleEngine()
        let r = rules(charger: .leave, battery: .leave, low: 20)
        #expect(e.step(r, pluggedIn: false, percent: 30, current: false).isEmpty)
        #expect(e.step(r, pluggedIn: false, percent: 20, current: false) == [LowPowerChange(true, .battery)])
        #expect(e.lowRuleTurnedOn)
        #expect(e.step(r, pluggedIn: true, percent: 20, current: false) == [LowPowerChange(false, .battery)],
                "charger rule leaves the charger's alone; the battery's is put back")
        #expect(!e.lowRuleTurnedOn)
        #expect(e.step(r, pluggedIn: false, percent: 90, current: false).isEmpty, "next unplug: nothing to do")
    }

    @Test func aBatterySettingTheUserMadeIsNeverUndone() {
        var e = LowPowerRuleEngine()
        let r = rules(charger: .leave, battery: .leave, low: 20)
        #expect(e.step(r, pluggedIn: false, percent: 30, current: true).isEmpty)
        #expect(e.step(r, pluggedIn: false, percent: 20, current: true).isEmpty, "already on, by hand")
        #expect(!e.lowRuleTurnedOn)
        #expect(e.step(r, pluggedIn: true, percent: 20, current: true).isEmpty)
    }

    @Test func risingAboveTheLowLevelUnpluggedPutsItBack() {
        var e = LowPowerRuleEngine()
        let r = rules(charger: .leave, battery: .leave, low: 20)
        _ = e.step(r, pluggedIn: false, percent: 21, current: false)
        #expect(e.step(r, pluggedIn: false, percent: 20, current: false) == [LowPowerChange(true, .battery)])
        #expect(e.step(r, pluggedIn: false, percent: 22, current: true) == [LowPowerChange(false, .battery)],
                "the gauge re-learned upwards")
        #expect(!e.lowRuleTurnedOn)
    }

    @Test func aBatteryRuleOfOnKeepsTheLowRulesSetting() {
        var e = LowPowerRuleEngine()
        let r = rules(charger: .turnOff, battery: .turnOn, low: 20)
        _ = e.step(r, pluggedIn: false, percent: 21, current: true)
        #expect(e.step(r, pluggedIn: false, percent: 20, current: true).isEmpty)
        #expect(e.step(r, pluggedIn: true, percent: 20, current: true) == [LowPowerChange(false, .charger)])
    }

    @Test func turningTheRulesOffForgetsWhatTheyDid() {
        var e = LowPowerRuleEngine()
        var r = rules(charger: .leave, battery: .leave, low: 20)
        _ = e.step(r, pluggedIn: false, percent: 21, current: false)
        _ = e.step(r, pluggedIn: false, percent: 20, current: false)
        r.enabled = false
        #expect(e.step(r, pluggedIn: true, percent: 20, current: true).isEmpty)
        #expect(!e.lowRuleTurnedOn)
    }

    @Test func noLowLevelRule() {
        let r = rules(battery: .leave, low: nil)
        #expect(r.situation(pluggedIn: false, percent: 3) == .battery)
    }

    @Test func plateausOwnDischargeIsNotOnBattery() {
        // The app passes "plugged in" while it holds the charger off, so its own discharge doesn't
        // flip the on-battery rule.
        var e = LowPowerRuleEngine()
        let r = rules(charger: .leave, battery: .turnOn)
        #expect(e.step(r, pluggedIn: true, percent: 90, current: false).isEmpty)
        #expect(e.step(r, pluggedIn: true, percent: 85, current: false).isEmpty)
    }

    @Test func toleratesOlderOrOddSavedRules() throws {
        let partial = try JSONDecoder().decode(LowPowerRules.self, from: Data(#"{"enabled": true}"#.utf8))
        #expect(partial.enabled && partial.onCharger == .turnOff && partial.lowPercent == 20)
        let odd = try JSONDecoder().decode(LowPowerRules.self, from: Data(#"{"onBattery": "sideways", "lowPercent": 90}"#.utf8))
        #expect(odd.onBattery == .leave && odd.lowPercent == LowPowerRules.lowPercentRange.upperBound)
        let none = try JSONDecoder().decode(LowPowerRules.self, from: Data(#"{"lowPercent": null}"#.utf8))
        #expect(none.lowPercent == nil)
        var r = rules(); r.lowPercent = 15
        #expect(try JSONDecoder().decode(LowPowerRules.self, from: JSONEncoder().encode(r)) == r)
    }
}

/// The Low Power rules through the app and the helper. Low Power Mode is an Energy Mode change, so a
/// rule's change the helper didn't make is sent again like a High Power rule's (SAFETY: "Energy Mode
/// change keeps failing"): every 30 s, at most five times, until the situation changes.
@Suite("Low Power rules, through the app")
@MainActor
struct LowPowerRulesModelTests {
    /// The daemon refuses every Energy Mode change while a setup check runs.
    final class CheckRunning { var now = false; var refused = 0 }

    /// `reads`: macOS's Energy Mode is read from the fake (`pmset -g custom`), as the app reads it.
    func start(_ mac: FakeMac, check: CheckRunning? = nil, storage: AppModel.Storage? = nil, reads: Bool = false) -> AppModel {
        var hooks = mac.hooks
        if reads { hooks.readEnergyModes = { [unowned mac] in EnergyModeReading(battery: mac.energyMode[.battery], charger: mac.energyMode[.charger]) } }
        if let check {
            let send = hooks.sendToHelper
            hooks.sendToHelper = { req, done in
                if check.now && req.command == .setEnergyMode {
                    check.refused += 1
                    done(.success(HelperResponse(ok: false, error: "A setup check is running on this Mac")))
                    return
                }
                send(req, done)
            }
        }
        let model = storage.map { AppModel(launchMode: .normal, persist: true, hooks: hooks, storage: $0) }
            ?? AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return model
    }

    func storage() -> AppModel.Storage {
        AppModel.Storage(defaults: MemoryStateStore(),
                         historyDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("plateau-lowpower-\(UUID().uuidString)"))
    }

    /// On battery at 25%, then the low level: the rule turns the battery's Low Power on.
    func reachTheLowLevel(_ mac: FakeMac, _ model: AppModel) async {
        mac.cablePluggedIn = false
        mac.level.percent = 25
        model.lowPowerRules = rules()
        mac.run(10, model: model)
        mac.level.percent = 20
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.energyMode[.battery] == .low, "the rule turned it on")
    }

    func rules(charger: LowPowerRules.Action = .leave, battery: LowPowerRules.Action = .leave, low: Int? = 20) -> LowPowerRules {
        var r = LowPowerRules()
        r.enabled = true; r.onCharger = charger; r.onBattery = battery; r.lowPercent = low
        return r
    }

    /// On battery at 25%, then the low level, with Plateau's first pmset run failing.
    func reachTheLowLevelWithAFailure(_ mac: FakeMac, _ model: AppModel) async {
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        mac.cablePluggedIn = false
        mac.level.percent = 25
        model.lowPowerRules = rules()
        mac.run(10, model: model)
        mac.energyModeExitStatus = 1
        mac.level.percent = 20
        mac.run(5, model: model)
        await drainMain()
    }

    @Test func aChangeTheHelperCouldntMakeIsSentAgain() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        let model = start(mac)
        await reachTheLowLevelWithAFailure(mac, model)
        #expect(mac.energyModeCalls == [EnergyModeChange(.low, .battery)] && mac.energyMode[.battery] == .automatic)
        #expect(model.lastActionMessage?.hasSuffix("Plateau tries again.") == true, "\(model.lastActionMessage ?? "")")
        mac.energyModeExitStatus = 0
        mac.run(40, model: model)
        await drainMain()
        #expect(mac.energyMode[.battery] == .low)
        #expect(mac.energyModeCalls.count == 2, "sent again once, 30 s later: \(mac.energyModeCalls)")
    }

    @Test func aChangeThatKeepsFailingIsGivenUpAfterFiveTriesUntilTheSituationChanges() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        let model = start(mac)
        await reachTheLowLevelWithAFailure(mac, model)
        for _ in 0..<5 { mac.run(30, model: model); await drainMain() }    // past the fifth try
        #expect(model.lastActionMessage?.contains("after 5 tries") == true, "said once it stops: \(model.lastActionMessage ?? "")")
        for _ in 0..<15 { mac.run(30, model: model); await drainMain() }   // ten minutes in all
        #expect(mac.energyModeCalls.count == AppModel.energyModeMaxTries, "\(mac.energyModeCalls.count) pmset runs")
        // A new situation tries again.
        mac.energyModeExitStatus = 0
        mac.cablePluggedIn = true
        mac.run(10, model: model); await drainMain()
        mac.cablePluggedIn = false
        mac.run(10, model: model); await drainMain()
        #expect(mac.energyMode[.battery] == .low, "\(mac.energyModeCalls)")
    }

    /// "On battery: On" that failed isn't sent once Plateau is plugged in again: it was for the battery.
    @Test func aChangeForASituationThatEndedIsDropped() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let model = start(mac)
        model.lowPowerRules = rules(battery: .turnOn, low: nil)
        mac.run(10, model: model)
        mac.energyModeExitStatus = 1
        mac.cablePluggedIn = false
        mac.run(5, model: model); await drainMain()
        mac.energyModeExitStatus = 0
        mac.cablePluggedIn = true
        mac.run(120, model: model); await drainMain()
        #expect(mac.energyModeCalls == [EnergyModeChange(.low, .battery)], "\(mac.energyModeCalls)")
        #expect(mac.energyMode[.battery] == .automatic)
    }

    /// The user's own change for that source is newer than the rule's waiting one.
    @Test func aChangeStillWaitingGivesWayToAChangeByHand() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let model = start(mac)
        model.lowPowerRules = rules(battery: .turnOn, low: nil)
        mac.run(10, model: model)
        mac.energyModeExitStatus = 1
        mac.cablePluggedIn = false
        mac.run(5, model: model); await drainMain()
        mac.energyModeExitStatus = 0
        model.setLowPowerMode(false)                 // by hand: off (it is off)
        await drainMain()
        mac.run(120, model: model); await drainMain()
        #expect(mac.energyMode[.battery] == .automatic, "\(mac.energyModeCalls)")
    }

    /// A check can take 15 minutes, longer than five tries: while the app knows one runs, the rule's
    /// change waits without using them up, and is sent when the check ends.
    @Test func aChangeDuringASetupCheckIsSentWhenTheCheckEnds() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let check = CheckRunning()
        let model = start(mac, check: check)
        model.lowPowerRules = rules(battery: .turnOn, low: nil)
        mac.run(10, model: model)
        check.now = true
        mac.setupStatus = SetupStatus(running: RunningCheck(feature: .macOSChargeLimit, startedAt: mac.now))
        model.setup = mac.setupStatus
        mac.cablePluggedIn = false
        for _ in 0..<30 { mac.run(30, model: model); await drainMain() }   // 15 minutes
        #expect(check.refused == 0, "nothing sent while the app knows a check runs")
        check.now = false
        mac.setupStatus = SetupStatus()
        mac.run(40, model: model); await drainMain()
        #expect(mac.energyMode[.battery] == .low, "\(mac.energyModeCalls)")
    }

    /// The same for a High Power rule's change.
    @Test func aHighPowerChangeDuringASetupCheckIsSentWhenTheCheckEnds() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        mac.temperatureC = 31
        mac.adapterWatts = 140
        let check = CheckRunning()
        let model = start(mac, check: check)
        mac.cablePluggedIn = false
        model.energyModeRules.enabled = true
        mac.run(10, model: model)
        check.now = true
        mac.setupStatus = SetupStatus(running: RunningCheck(feature: .macOSChargeLimit, startedAt: mac.now))
        model.setup = mac.setupStatus
        mac.cablePluggedIn = true
        for _ in 0..<30 { mac.run(30, model: model); await drainMain() }
        #expect(check.refused == 0)
        check.now = false
        mac.setupStatus = SetupStatus()
        mac.run(40, model: model); await drainMain()
        #expect(mac.energyMode[.charger] == .high, "\(mac.energyModeCalls)")
    }

    // MARK: The low-battery rule's Low Power is Plateau's to put back

    /// It's saved: Plateau quitting or the Mac restarting on battery doesn't leave it for the next unplug.
    @Test func theLowRulesLowPowerIsPutBackAfterARelaunch() async throws {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let saved = storage()
        let first = start(mac, storage: saved)
        await reachTheLowLevel(mac, first)
        let second = start(mac, storage: saved)
        mac.run(10, model: second)
        mac.cablePluggedIn = true
        mac.run(20, model: second)
        await drainMain()
        #expect(mac.energyMode[.battery] == .automatic, "\(mac.energyModeCalls)")
        second.save()
        let text = String(decoding: try #require(saved.defaults.data(forKey: "plateau.state")), as: UTF8.self)
        #expect(!text.contains("lowRuleBatteryBefore"), "nothing of Plateau's left: nothing written")
    }

    /// The Mac ran flat at the low level and opens Plateau already on the charger: there's no plug-in to
    /// see, and it's still put back.
    @Test func theLowRulesLowPowerIsPutBackWhenPlateauOpensOnTheCharger() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let saved = storage()
        let first = start(mac, storage: saved)
        await reachTheLowLevel(mac, first)
        mac.cablePluggedIn = true
        mac.level.percent = 40
        let second = start(mac, storage: saved)
        mac.run(20, model: second)
        await drainMain()
        #expect(mac.energyMode[.battery] == .automatic, "\(mac.energyModeCalls)")
    }

    /// What the battery had before the rule (High Power, chosen in System Settings) is what comes back.
    @Test func theLowRulePutsBackWhatTheBatteryHadBefore() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .high, .charger: .automatic]
        let model = start(mac, reads: true)
        await reachTheLowLevel(mac, model)
        mac.cablePluggedIn = true
        mac.run(20, model: model)
        await drainMain()
        #expect(mac.energyMode[.battery] == .high, "\(mac.energyModeCalls)")
    }

    /// Changed in System Settings since (here to High Power): not Plateau's any more, so left as it is.
    @Test func aBatteryModeChosenSinceIsLeft() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let model = start(mac, reads: true)
        await reachTheLowLevel(mac, model)
        mac.energyMode[.battery] = .high
        mac.cablePluggedIn = true
        mac.run(30, model: model)
        await drainMain()
        #expect(mac.energyMode[.battery] == .high, "\(mac.energyModeCalls)")
        #expect(model.lowRuleBatteryBefore == nil)
    }

    /// While Energy Mode can't be switched (the helper down, or its switch off) it waits, and is put back
    /// once it can be.
    @Test func theLowRulesLowPowerWaitsWhileItCantBeSwitched() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let model = start(mac)
        await reachTheLowLevel(mac, model)
        mac.helperDown = true
        mac.run(40, model: model)
        mac.cablePluggedIn = true
        mac.run(60, model: model)
        await drainMain()
        #expect(mac.energyMode[.battery] == .low)
        mac.helperDown = false
        mac.run(60, model: model)
        await drainMain()
        #expect(mac.energyMode[.battery] == .automatic, "\(mac.energyModeCalls)")
    }

    /// A put-back that keeps failing is given up after five tries, as the High Power rules' is, and then
    /// tried every five minutes rather than every 30 seconds.
    @Test func aPutBackThatKeepsFailingIsTriedEveryFiveMinutes() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let model = start(mac)
        await reachTheLowLevel(mac, model)
        let tries = { mac.energyModeCalls.filter { $0 == EnergyModeChange(.automatic, .battery) }.count }
        mac.energyModeExitStatus = 1
        mac.cablePluggedIn = true
        for _ in 0..<6 { mac.run(30, model: model); await drainMain() }
        #expect(tries() == 5, "\(mac.energyModeCalls)")
        #expect(model.lastActionMessage?.hasSuffix("Plateau tries again every 5 minutes.") == true, "\(model.lastActionMessage ?? "")")
        for _ in 0..<7 { mac.run(30, model: model); await drainMain() }
        #expect(tries() == 5, "nothing for five minutes")
        for _ in 0..<4 { mac.run(30, model: model); await drainMain() }
        #expect(tries() == 6, "then one try")
        mac.energyModeExitStatus = 0
        for _ in 0..<12 { mac.run(30, model: model); await drainMain() }
        #expect(mac.energyMode[.battery] == .automatic && model.lowRuleBatteryBefore == nil, "\(mac.energyModeCalls)")
    }

    /// Turning the rules off forgets what they did (`turningTheRulesOffForgetsWhatTheyDid`): the battery's
    /// Low Power is left as it is, as every other rule's setting is.
    @Test func switchingTheRulesOffLeavesTheirLowPower() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let model = start(mac)
        await reachTheLowLevel(mac, model)
        model.lowPowerRules.enabled = false
        mac.run(10, model: model)
        mac.cablePluggedIn = true
        mac.run(30, model: model)
        await drainMain()
        #expect(mac.energyMode[.battery] == .low)
        #expect(model.lowRuleBatteryBefore == nil)
    }
}

/// A scheduled Low Power task is logged when the helper answers, not before.
@Suite("Schedule: Low Power waits for the helper")
@MainActor
struct ScheduleLowPowerOutcomeTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        return model
    }

    @Test func itSaysSentThenDone() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        let model = start(mac)
        mac.replyDelay = 2
        var final: String?
        #expect(model.perform(.lowPowerMode(true)) { final = $0 } == AppModel.sentToHelperOutcome)
        #expect(final == nil, "not settled before the helper answers")
        mac.run(5, model: model)
        #expect(final == "Done")
        #expect(mac.pmsetCalls.count == 1)
    }

    @Test func aHelperThatDoesntAnswerIsLoggedAsFailed() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        let model = start(mac)
        mac.replyDelay = 30                                  // past the client's timeout
        var final: String?
        _ = model.perform(.lowPowerMode(true)) { final = $0 }
        mac.run(15, model: model)
        #expect(final == "Failed: Low Power Mode wasn't changed: the helper didn't answer")
    }
}
