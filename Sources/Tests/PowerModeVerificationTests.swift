import Foundation
import Testing

/// macOS's Energy Mode per source, in memory, as `pmset -g` would read it.
final class FakeEnergyModes {
    var reading: EnergyModeReading
    var sets: [(EnergyMode, PowerSourceScope)] = []
    /// The set with this 1-based index throws.
    var failSet: Int?
    /// The set with this 1-based index returns 0 but changes nothing (a mode the Mac ignores).
    var ignoreSet: Int?
    /// macOS's own Low Power flag (`lowpowermode`) follows the mode. nil: the report has no such line.
    var flagFollows: Bool? = true

    init(charger: EnergyMode?, battery: EnergyMode?) {
        reading = EnergyModeReading()
        reading.charger = charger
        reading.battery = battery
        reading.chargerLowPowerFlag = charger.map { $0 == .low }
        reading.batteryLowPowerFlag = battery.map { $0 == .low }
    }

    func check() -> PowerModeVerification {
        PowerModeVerification(
            read: { [unowned self] in reading },
            set: { [unowned self] mode, scope in
                sets.append((mode, scope))
                if sets.count == failSet { throw HelperError.unsupported("pmset failed") }
                if sets.count == ignoreSet { return 0 }
                if scope == .battery { reading.battery = mode } else { reading.charger = mode }
                let flag: Bool? = flagFollows.map { $0 ? mode == .low : false }
                if scope == .battery { reading.batteryLowPowerFlag = flag } else { reading.chargerLowPowerFlag = flag }
                return 0
            })
    }
}

@Suite("Setup checks: Energy Mode and power samples")
struct PowerModeVerificationTests {
    @Test func setsADifferentModeOnEachSourceAndPutsItBack() {
        let fake = FakeEnergyModes(charger: .high, battery: .automatic)
        let first = fake.reading
        let r = fake.check().run()
        #expect(r.passed, "\(r.detail)")
        #expect(fake.reading == first)
        let changes = fake.sets.prefix(2)
        #expect(changes.map(\.1) == [.charger, .battery])
        #expect(changes.first?.0 != .high && changes.last?.0 != .automatic)
        #expect(fake.sets.count == 4, "two changes, two restores")
    }

    /// Low Power Mode rests on this check, so every run must write Low Power, not whichever mode comes
    /// first (version 1 only did when a source happened to be on Automatic).
    @Test func lowPowerIsTriedOnEverySourceThatIsntAlreadyInIt() {
        let fake = FakeEnergyModes(charger: .high, battery: .automatic)
        let r = fake.check().run()
        #expect(r.passed, "\(r.detail)")
        #expect(fake.sets.prefix(2).map(\.0) == [.low, .low])
        #expect(fake.sets.suffix(2).map(\.0) == [.automatic, .high], "put back, the last one first")
        #expect(r.detail.contains("set Low Power on the charger and on the battery"))
        #expect(r.detail.contains("macOS's own Low Power flag followed"))
    }

    @Test func aSourceAlreadyInLowPowerGetsAutomaticInstead() {
        let fake = FakeEnergyModes(charger: .low, battery: .automatic)
        let r = fake.check().run()
        #expect(r.passed, "\(r.detail)")
        #expect(fake.sets.prefix(2).map(\.0) == [.automatic, .low])
        #expect(r.detail.contains("Automatic on the charger") && r.detail.contains("Low Power on the battery"))
    }

    /// The flag is evidence, not a condition: the check still passes on the mode reading back, and says
    /// what the flag did.
    @Test func itSaysWhenTheLowPowerFlagDidntFollowOrWasntReported() {
        let stays = FakeEnergyModes(charger: .high, battery: .automatic)
        stays.flagFollows = false
        let r1 = stays.check().run()
        #expect(r1.passed && r1.detail.contains("macOS's own Low Power flag didn't follow"), "\(r1.detail)")
        let silent = FakeEnergyModes(charger: .high, battery: .automatic)
        silent.flagFollows = nil
        silent.reading.chargerLowPowerFlag = nil; silent.reading.batteryLowPowerFlag = nil
        let r2 = silent.check().run()
        #expect(r2.passed && r2.detail.contains("macOS's own Low Power flag wasn't reported"), "\(r2.detail)")
    }

    /// The check changed, so a pass from the version before doesn't count (security audit L1): it runs again.
    @Test func aPassFromTheCheckBeforeDoesntCount() {
        #expect(SetupFeature.powerMode.checkVersion == 2)
        #expect(SetupFeature.allCases.filter { $0 != .powerMode }.allSatisfy { $0.checkVersion == 1 })
        let stamp = "Mac16,7 macOS 26C62"
        let old = CheckRecord(feature: .powerMode, result: .passed, stamp: stamp, checkVersion: 1, helperSource: "x", finishedAt: Date())
        #expect(!old.stillCounts(stamp: stamp))
        let new = CheckRecord(feature: .powerMode, result: .passed, stamp: stamp, checkVersion: 2, helperSource: "x", finishedAt: Date())
        #expect(new.stillCounts(stamp: stamp))
    }

    @Test func failsWhenReadBackDiffers() {
        let fake = FakeEnergyModes(charger: .high, battery: .automatic)
        let first = fake.reading
        fake.ignoreSet = 1
        let r = fake.check().run()
        #expect(!r.passed)
        #expect(r.detail.contains("read back"))
        #expect(fake.reading == first)
        #expect(!fake.sets.contains { $0.1 == .battery }, "stops at the first failure")
    }

    @Test func restoresEvenWhenTheSecondSetFails() {
        let fake = FakeEnergyModes(charger: .high, battery: .automatic)
        let first = fake.reading
        fake.failSet = 2
        let r = fake.check().run()
        #expect(!r.passed)
        #expect(fake.reading == first)
        #expect(fake.sets.contains { $0.1 == .charger && $0.0 == .high }, "the charger's change was put back")
    }

    @Test func refusesWhenAModeIsUnreadable() {
        let fake = FakeEnergyModes(charger: .high, battery: nil)
        let r = fake.check().run()
        #expect(!r.passed && fake.sets.isEmpty)
    }

    @Test func powerSamplePassesOnlyWithCpuAndGpu() {
        #expect(PowerSampleCheck.passed(PowerSample(cpuMilliwatts: 1200, gpuMilliwatts: 40)))
        #expect(PowerSampleCheck.passed(PowerSample(cpuMilliwatts: 0, gpuMilliwatts: 0)))
        #expect(!PowerSampleCheck.passed(PowerSample(cpuMilliwatts: 1200)))
        #expect(!PowerSampleCheck.passed(PowerSample(gpuMilliwatts: 40)))
        #expect(!PowerSampleCheck.passed(PowerSample(combinedMilliwatts: 1240)))
    }

    /// Final review I2: the daemon's check read `pmset -g`, which has no per-source sections, so it
    /// failed on every Mac. Read-only: `pmset -g custom` on the Mac running the tests.
    @Test func readsBothSourcesOnThisMac() {
        let reading = PowerModeVerification.readLive(timeout: 5)
        #expect(reading?.charger != nil && reading?.battery != nil)
    }
}
