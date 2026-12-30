import Foundation
import Testing

/// A Mac whose `pmset` has `lowpowermode` but no `powermode` (a MacBook Air): Low Power Mode works, and
/// High Power is never offered or sent.
@MainActor
@Suite("A Mac with only Low Power Mode")
struct LowPowerOnlyMacTests {
    static let air = EnergyModeReading.parse("Battery Power:\n lowpowermode 0\nAC Power:\n lowpowermode 0\n")
    static let pro = EnergyModeReading(battery: .automatic, charger: .high)

    final class Pmset {
        var reading: EnergyModeReading?
        var reads = 0
        var runs: [[String]] = []
        init(_ reading: EnergyModeReading?) { self.reading = reading }
        lazy var writer = EnergyModeWriter(read: { [unowned self] in reads += 1; return reading },
                                           run: { [unowned self] in runs.append($0); return 0 })
    }

    @Test func theSettingThisMacHasIsWritten() throws {
        let air = Pmset(Self.air), pro = Pmset(Self.pro)
        for p in [air, pro] {
            _ = try p.writer.set(.low, .battery)
            _ = try p.writer.set(.automatic, .charger)
            #expect(p.reads == 1, "looked up once")
        }
        #expect(air.runs == [["-b", "lowpowermode", "1"], ["-c", "lowpowermode", "0"]])
        #expect(pro.runs == [["-b", "powermode", "1"], ["-c", "powermode", "0"]])
    }

    @Test func highPowerIsRefusedWithoutRunningPmset() {
        let air = Pmset(Self.air)
        #expect(throws: HelperError.unsupported("This Mac has no High Power Mode")) { try air.writer.set(.high, .charger) }
        #expect(air.runs.isEmpty)
    }

    /// Guessing `powermode` could report success on a Mac without it, or send High Power.
    @Test func aFailedLookUpSendsNothingAndIsntKept() throws {
        let p = Pmset(nil)
        let unread = HelperError.unsupported("macOS's Energy Mode couldn't be read")
        #expect(throws: unread) { try p.writer.set(.low, .battery) }
        p.reading = EnergyModeReading()
        #expect(throws: unread) { try p.writer.set(.high, .charger) }
        #expect(p.runs.isEmpty)
        p.reading = Self.air
        _ = try p.writer.set(.low, .battery)
        #expect(p.runs == [["-b", "lowpowermode", "1"]])
    }

    /// The Energy Mode check reads macOS first, with more time: its first change doesn't look again.
    @Test func theChecksOwnReadingIsEnough() throws {
        let p = Pmset(nil)
        p.writer.learn(from: Self.air)
        p.writer.learn(from: nil)
        _ = try p.writer.set(.low, .charger)
        #expect(p.reads == 0 && p.runs == [["-c", "lowpowermode", "1"]])
    }

    @Test func theFirstChangeAnswersBeforeTheAppGivesUp() {
        #expect(EnergyModeWriter.lookUpTimeout + HelperDaemonLimits.pmsetTimeout < Double(HelperClient.defaultTimeout))
    }

    /// High Power rules saved from another Mac do nothing here, and leave the charger to the Low Power rules.
    @Test func theAppOffersLowPowerButNotHighPower() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        mac.cablePluggedIn = false
        mac.temperatureC = 31
        let model = mac.launch(running: 5) { $0.readEnergyModes = { Self.air } }
        model.energyModeRules.enabled = true
        var lp = LowPowerRules(); lp.enabled = true; lp.onCharger = .turnOn
        model.lowPowerRules = lp
        mac.run(10, model: model)
        mac.cablePluggedIn = true
        mac.adapterWatts = 140
        mac.run(10, model: model)
        await drainMain()
        #expect(model.canSwitchLowPowerMode && !model.canSwitchHighPower && !model.energyModeRulesActive)
        #expect(model.feature(.highPowerRules)?.state == .unsupported && model.feature(.lowPowerMode)?.state == .works)
        #expect(mac.energyModeCalls == [EnergyModeChange(.low, .charger)])
        model.setEnergyMode(.high, source: .charger)
        await drainMain()
        #expect(mac.energyModeCalls.count == 1, "High Power isn't sent")
    }

    /// A reading that fails (`pmset` timed out) says nothing about High Power: the last one that worked counts.
    @Test func aFailedReadingDoesntBringHighPowerBack() {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = mac.launch(running: 5) { $0.readEnergyModes = { Self.air } }
        model.energyModeRules.enabled = true
        for failed in [nil, EnergyModeReading()] {
            model.energyModeReading = failed
            #expect(model.hasNoHighPower && !model.canSwitchHighPower && !model.energyModeRulesActive)
        }
        model.energyModeReading = Self.pro
        #expect(!model.hasNoHighPower && model.canSwitchHighPower)
    }

    @Test func theWordsLeaveHighPowerOut() {
        #expect(SetupRow.turnsOn(.powerMode, noHighPower: true) == "Turns on: Low Power Mode")
        #expect(SetupNotices.passed(.powerMode, noHighPower: true) == "Energy Mode passed its check on this Mac. On now: Low Power Mode.")
    }
}
