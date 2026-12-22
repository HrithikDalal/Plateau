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

    init(charger: EnergyMode?, battery: EnergyMode?) {
        reading = EnergyModeReading()
        reading.charger = charger
        reading.battery = battery
    }

    func check() -> PowerModeVerification {
        PowerModeVerification(
            read: { [unowned self] in reading },
            set: { [unowned self] mode, scope in
                sets.append((mode, scope))
                if sets.count == failSet { throw HelperError.unsupported("pmset failed") }
                if sets.count == ignoreSet { return 0 }
                if scope == .battery { reading.battery = mode } else { reading.charger = mode }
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
