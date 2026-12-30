import Foundation
import Testing

/// The numbers on screen and the charts: true to the reading, and the same wherever they show.
@Suite("Numbers: axes, gaps, signs and regions")
@MainActor
struct NumbersTests {
    private func launch(charging: Bool, mA: Int) -> AppModel {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true), macOSLimit: prefs)
        mac.level.percent = 60
        mac.charging = charging
        mac.amperageMA = mA
        return mac.launch(limit: prefs, running: 10)
    }

    /// macOS can call the battery charging while current flows out of it (a weak charger, or a flag that
    /// changed before the current did). The readout goes by the current, so the chip and the gauge do too.
    @Test func aBatteryGivingPowerIsntShownAsCharging() {
        let m = launch(charging: true, mA: -900)
        #expect(m.physical?.drawingOnBattery == true)
        #expect(m.statusTitle == "Battery assisting")
        #expect(m.gaugeFlow == .none)
        let real = launch(charging: true, mA: 3000)
        #expect(real.statusTitle == "Charging" && real.gaugeFlow == .into)
    }

    /// Just past the threshold the rounded temperature is the threshold itself.
    @Test(arguments: [(35.04, "Battery is just above 35 °C"), (35.2, "Battery at \(35.2) °C is above 35 °C")])
    func theHeatReasonNeverSaysANumberIsAboveItself(_ t: Double, _ words: String) {
        var settings = ChargeSettings()
        settings.heatProtectionEnabled = true
        settings.maxTemperatureC = 35
        var c = ChargeController()
        let s = BatterySnapshot(percent: 60, isPluggedIn: true, isCharging: true, amperageMA: 3000, temperatureC: t)
        let out = c.step(s, settings: settings, now: Date(timeIntervalSince1970: 1_800_000_000), canHoldLimit: true)
        #expect(out.mode == .heatPaused)
        #expect(out.reason.hasPrefix(words + ":"), "\(out.reason)")
    }

    /// A new battery often holds more than its design capacity: the axis follows it past 100%.
    @Test(arguments: [([104.0], 102.0, 106.0), ([101.4, 101.9], 98, 104), ([92.3], 89, 95), ([92.0], 90, 94), ([99.6], 96, 100), ([100], 98, 100)])
    func theCapacityAxisHoldsEveryReading(_ health: [Double], _ lo: Double, _ hi: Double) {
        let axis = CapacityAxis.range(health)
        #expect(health.allSatisfy(axis.contains))
        #expect(axis == lo...hi)
        let middle = (axis.lowerBound + axis.upperBound) / 2
        #expect(middle == middle.rounded(), "the middle mark's label is its value")
    }

    @Test func aNightAsleepIsAHoleAndAMissedReadingIsnt() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func sample(_ minute: Double) -> HistorySample {
            HistorySample(BatterySnapshot(timestamp: t0 + minute * 60, percent: 80, isPluggedIn: true, isCharging: false))
        }
        let runs = [0, 1, 2, 5, 6, 480, 481].map(sample).runs
        #expect(runs.map(\.samples.count) == [5, 2])
        #expect([HistorySample]().runs.isEmpty)
    }

    /// A week's chart draws fewer points, but loses no peak, no gap and no end.
    @Test func aWeekIsDrawnWithFewerPointsAndEveryPeak() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let week = (0..<10_080).filter { !(3_000..<3_400).contains($0) }.map { (minute: Int) -> HistorySample in
            let amperage: Int = minute == 5_000 ? 7_000 : minute == 5_003 ? -6_000 : minute % 7
            let systemPower: Double = minute == 5_005 ? 90 : 11
            return HistorySample(BatterySnapshot(timestamp: t0 + Double(minute) * 60, percent: 80, isPluggedIn: true, isCharging: false,
                                                 voltageMV: 12_000, amperageMA: amperage, systemPowerW: systemPower))
        }
        let lines = week.lines(over: 604_800, of: { $0.batteryPowerW }, { $0.systemPowerW ?? 0 }), drawn = lines.flatMap(\.samples)
        #expect(lines.count == 2 && lines.map(\.id) == week.runs.map(\.id))
        #expect(drawn.count < 2_600)
        #expect(drawn.map(\.timestamp) == drawn.map(\.timestamp).sorted())
        #expect(lines.map { $0.samples.first?.timestamp } == week.runs.map { $0.samples.first?.timestamp })
        #expect(lines.map { $0.samples.last?.timestamp } == week.runs.map { $0.samples.last?.timestamp })
        #expect(drawn.map(\.batteryPowerW).max() == 84 && drawn.map(\.batteryPowerW).min() == -72 && drawn.compactMap(\.systemPowerW).max() == 90)
        #expect(week.lines(over: 86_400, of: { $0.batteryPowerW }) == week.runs, "a day has room for every reading")
    }

    @Test func numbersTakeTheRegionsDecimalMarkAndAreStillSpoken() {
        #expect(decimal(92.04, locale: Locale(identifier: "de_DE")) == "92,0")
        #expect(decimal(92.04, locale: Locale(identifier: "en_US")) == "92.0")
        #expect(decimal(12.196, 2, locale: Locale(identifier: "en_DE")) == "12,20")
        #expect(Spoken.words("12,20 V") == "12,20 volts")
        #expect(Spoken.words("\u{2212}9,0 W") == "minus 9 watts")
        #expect(Spoken.words("92,0%") == "92,0 percent")
    }
}
