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

    @Test func lowpowermodeIsNotMistakenForPowermode() {
        let r = EnergyModeReading.parse("Battery Power:\n lowpowermode 1\n")
        #expect(r.battery == nil)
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
        var hooks = mac.hooks
        hooks.readEnergyModes = read
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return model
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
        let mac = FakeMac(policy: WritePolicy(lowPowerMode: true))
        var reads = 0
        let model = start(mac) { reads += 1; return EnergyModeReading(battery: .automatic, charger: mac.lowPower[.charger] == true ? .low : .automatic) }
        mac.run(5, model: model)
        #expect(model.energyModeShown.value == "Automatic")
        model.setLowPowerMode(true)
        await drainMain()
        #expect(reads == 2, "read again straight after the change")
        #expect(model.energyModeShown.value == "Low Power")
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
