import Foundation
import Testing

/// What VoiceOver hears where the screen shows more than the words said before.
@Suite("Accessibility: what the screen shows is said")
@MainActor
struct SpokenStatesTests {
    /// The icon shows what the battery does whether or not Plateau holds it.
    @Test func theMenuBarItemSaysWhatTheBatteryDoesWhenNothingIsEnforced() {
        let prefs = FakeMacOSLimit(state: 0, limit: 80)
        let mac = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        mac.level.percent = 85
        let model = mac.launch(limit: prefs)
        mac.charging = true
        mac.run(10, model: model)
        #expect(!model.isEnforced)
        #expect(model.menuBarSpoken == "Plateau, \(model.snapshot?.percent ?? 0) percent, Charging, not enforced")
    }

    /// "Icon and time left" and "Icon and battery power" show something other than the charge.
    @Test func theMenuBarItemSaysTheTimeOrPowerItShows() {
        let s = BatterySnapshot(timestamp: Date(), percent: 64, isPluggedIn: false, isCharging: false,
                                voltageMV: 12_000, amperageMA: -750, minutesToEmpty: 190)
        #expect(MenuBarStyle.iconAndTime.spoken(for: s) == "3 hours 10 minutes left")
        #expect(MenuBarStyle.iconAndPower.spoken(for: s) == "battery, giving 9 watts")
        #expect(MenuBarStyle.iconAndPercent.spoken(for: s) == nil && MenuBarStyle.iconOnly.spoken(for: s) == nil)
        var unknown = s
        unknown.minutesToEmpty = nil
        #expect(MenuBarStyle.iconAndTime.spoken(for: unknown) == nil, "it shows the charge then")
    }

    /// docs/accessibility.md: units are spoken as words. These were read as letters.
    @Test func everyUnitOnTheStatsIsAWord() {
        #expect(Spoken.words("\u{2212}693 mA") == "minus 693 milliamps")
        #expect(Spoken.words(String(format: "%.2f V", 12.42)) == "12.42 volts")
        #expect(Spoken.words(String(format: "%.1f °C", 30.5)) == "30.5 degrees Celsius")
        #expect(Spoken.words("1 h 1 min") == "1 hour 1 minute")
        #expect(Spoken.words("2 h left, 80%") == "2 hours left, 80 percent")
        #expect(Spoken.words("High Power") == "High Power")
    }
}
