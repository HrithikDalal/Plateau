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
        #expect(e.step(r, pluggedIn: false, percent: 5, current: false) == nil)
        #expect(e.lastSituation == nil)
    }

    @Test func actsOnlyWhenTheSituationChanges() {
        var e = LowPowerRuleEngine()
        let r = rules(charger: .turnOff, battery: .turnOn)
        #expect(e.step(r, pluggedIn: true, percent: 60, current: false) == nil, "first reading only records")
        #expect(e.step(r, pluggedIn: false, percent: 60, current: false) == true, "unplugged: turn on")
        // The user turns it off by hand while still on battery: left alone.
        #expect(e.step(r, pluggedIn: false, percent: 59, current: false) == nil)
        #expect(e.step(r, pluggedIn: true, percent: 59, current: false) == nil, "on the charger, already off")
        #expect(e.step(r, pluggedIn: false, percent: 59, current: false) == true, "unplugged again")
    }

    @Test func lowLevelTurnsItOnEvenWhenBatteryRuleLeavesIt() {
        var e = LowPowerRuleEngine()
        let r = rules(battery: .leave, low: 20)
        #expect(e.step(r, pluggedIn: false, percent: 40, current: false) == nil)
        #expect(e.step(r, pluggedIn: false, percent: 21, current: false) == nil)
        #expect(e.step(r, pluggedIn: false, percent: 20, current: false) == true)
        #expect(e.step(r, pluggedIn: false, percent: 19, current: true) == nil)
        #expect(e.step(r, pluggedIn: true, percent: 19, current: true) == false, "charger rule turns it off")
    }

    @Test func firstReadingAfterLaunchOrEnablingLeavesAManualChoiceAlone() {
        var e = LowPowerRuleEngine()
        var r = rules(charger: .leave, battery: .turnOn)
        #expect(e.step(r, pluggedIn: false, percent: 60, current: false) == nil, "on battery at launch: left off")
        #expect(e.lastSituation == .battery)
        r.enabled = false
        #expect(e.step(r, pluggedIn: false, percent: 60, current: false) == nil)
        r.enabled = true
        #expect(e.step(r, pluggedIn: false, percent: 60, current: false) == nil, "turning the rules on isn't a change either")
        #expect(e.step(r, pluggedIn: false, percent: 20, current: false) == true, "reaching the low level is")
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
        #expect(e.step(r, pluggedIn: true, percent: 90, current: false) == nil)
        #expect(e.step(r, pluggedIn: true, percent: 85, current: false) == nil)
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
