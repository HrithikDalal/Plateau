import Foundation
import Testing

/// `pmset -g custom` in the shape this Mac prints it (2026-12-20), trimmed to the lines that matter.
private let customTwoSources = """
Battery Power:
 lowpowermode         0
 powermode            0
 sleep                1
AC Power:
 lowpowermode         0
 powermode            2
 sleep                1
"""

@Suite("Energy Mode reading")
struct EnergyModeReadingTests {
    @Test func bothSourcesAreRead() {
        let r = EnergyModeReading.parse(customTwoSources)
        #expect(r.battery == .automatic)
        #expect(r.charger == .high)
    }

    /// Beside a `powermode` line on any source, `lowpowermode` never stands in for a mode.
    @Test func lowpowermodeIsNotMistakenForPowermode() {
        let r = EnergyModeReading.parse("Battery Power:\n lowpowermode 1\nAC Power:\n powermode 0\n")
        #expect(r.battery == nil && r.charger == .automatic && !r.onlyLowPower)
        #expect(EnergyModeReading.parse("AC Power:\n lowpowermode 1\n powermode 7\n").charger == nil)
    }

    /// A MacBook Air (Mac16,13, macOS 26.6.2) lists `lowpowermode` and no `powermode`.
    @Test func aMacWithOnlyLowPowerModeIsRead() {
        let r = EnergyModeReading.parse("Battery Power:\n lowpowermode         1\n powernap             1\nAC Power:\n lowpowermode         0\n")
        #expect(r.onlyLowPower && r.battery == .low && r.charger == .automatic)
        #expect(!EnergyModeReading.parse(customTwoSources).onlyLowPower)
    }

    /// macOS's own Low Power flag per source (`lowpowermode`), read beside the mode: the Energy Mode
    /// check notes whether it follows `powermode 1`.
    @Test func theLowPowerFlagIsReadPerSource() {
        let r = EnergyModeReading.parse(customTwoSources)
        #expect(r.batteryLowPowerFlag == false && r.chargerLowPowerFlag == false)
        let on = EnergyModeReading.parse("Battery Power:\n lowpowermode 1\n powermode 1\nAC Power:\n powermode 2\n")
        #expect(on.batteryLowPowerFlag == true && on.battery == .low)
        #expect(on.chargerLowPowerFlag == nil && on.charger == .high)
        #expect(on.lowPowerFlag(for: .battery) == true)
    }

    @Test func aMissingSectionOrAnUnknownNumberIsNil() {
        let r = EnergyModeReading.parse("AC Power:\n powermode 7\n")
        #expect(r.charger == nil)
        #expect(r.battery == nil)
        #expect(EnergyModeReading.parse("") == EnergyModeReading())
    }

    @Test func otherSourcesAreIgnoredAndTheFirstLineCounts() {
        let text = "UPS Power:\n powermode 1\nAC Power:\n powermode 2\n powermode 0\n"
        let r = EnergyModeReading.parse(text)
        #expect(r.charger == .high)
        #expect(r.battery == nil)
    }

    @Test func onlyReportArgumentsAreRun() {
        guard case .failure(let f) = PmsetReport.run(["-h"], timeout: 1) else {
            Issue.record("only -g reports may run"); return
        }
        #expect(f.reason == "not a report")
    }
}

@MainActor
@Suite("Energy Mode on Overview")
struct EnergyModeShownTests {
    func start(_ mac: FakeMac, read: @escaping () -> EnergyModeReading?) -> AppModel {
        return mac.launch { $0.readEnergyModes = read }
    }

    @Test func theSourceInUseIsShownAndPlateausHighIsNamed() {
        let mac = FakeMac(policy: WritePolicy())
        var reads = 0
        let model = start(mac) { reads += 1; return EnergyModeReading(battery: .automatic, charger: .high) }
        mac.run(5, model: model)
        #expect(reads == 1)
        #expect(model.energyModeShown.value == "High Power")
        #expect(model.energyModeShown.detail == "on the charger")
        model.energyModeSetHigh = true
        #expect(model.energyModeShown.detail == "set by Plateau")
        #expect(model.energyModeNowText == "High Power on the charger, Automatic on battery")
        mac.run(30, model: model)
        #expect(reads == 1, "read at most once a minute")
        mac.run(35, model: model)
        #expect(reads == 2)
    }

    @Test func aLowPowerChangeIsShownAtOnce() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        var reads = 0
        let model = start(mac) { reads += 1; return EnergyModeReading(battery: .automatic, charger: mac.lowPower[.charger] == true ? .low : .automatic) }
        mac.run(5, model: model)
        #expect(model.energyModeShown.value == "Automatic")
        model.setLowPowerMode(true)
        await drainMain()
        #expect(reads == 2, "read again straight after the change")
        #expect(model.energyModeShown.value == "Low Power")
    }

    /// Low Power switched on in System Settings a moment ago: the reading (up to a minute old) still says
    /// Automatic, but macOS's live flag says on. Turning it off must still be sent.
    @Test func turningLowPowerOffTrustsTheLiveFlagOverAnOldReading() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = start(mac) { EnergyModeReading(battery: .automatic, charger: .automatic) }
        mac.run(5, model: model)
        mac.energyMode[.charger] = .low
        mac.run(5, model: model)
        model.setLowPowerMode(false)
        await drainMain()
        #expect(mac.energyModeCalls.last == EnergyModeChange(.automatic, .charger))
    }

    /// The other way round: the reading says Low Power and the flag says off. Still sent: leaving Low
    /// Power on when asked to turn it off is the worse mistake.
    @Test func turningLowPowerOffTrustsAReadingOfLowPowerToo() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = start(mac) { EnergyModeReading(battery: .automatic, charger: .low) }
        mac.run(5, model: model)
        model.setLowPowerMode(false)
        await drainMain()
        #expect(mac.energyModeCalls.last == EnergyModeChange(.automatic, .charger))
    }

    /// Both say it's off (High Power on the charger): nothing is sent, so High Power stays.
    @Test func turningLowPowerOffLeavesHighPowerAlone() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = start(mac) { EnergyModeReading(battery: .automatic, charger: .high) }
        mac.run(5, model: model)
        model.setLowPowerMode(false)
        await drainMain()
        #expect(mac.energyModeCalls.isEmpty)
    }

    @Test func theLiveLowPowerFlagWinsOverAnOldReading() {
        let mac = FakeMac(policy: WritePolicy())
        mac.lowPower[.charger] = true
        let model = start(mac) { EnergyModeReading(battery: .automatic, charger: .automatic) }
        mac.run(5, model: model)
        #expect(model.energyModeShown.value == "Low Power")
    }

    @Test func whileThePlateauHoldsTheChargerOffTheBatterysModeIsShown() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 80
        let model = start(mac) { EnergyModeReading(battery: .automatic, charger: .high) }
        mac.run(5, model: model)
        #expect(model.startDischarge(to: 50) == nil)
        mac.run(5, model: model)
        #expect(model.chargerHeldOff)
        #expect(model.energyModeShown.value == "Automatic", "macOS reports it unplugged and uses its battery setting")
    }

    @Test func withoutAReadingOnlyLowPowerIsKnown() {
        let mac = FakeMac(policy: WritePolicy())
        let model = start(mac) { nil }
        mac.run(5, model: model)
        #expect(model.energyModeShown.value == "–")
        #expect(model.energyModeShown.detail == "macOS doesn't report it", "read, and nothing reported")
        #expect(model.energyModeNowText == nil)
    }
}
