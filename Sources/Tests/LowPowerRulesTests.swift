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
