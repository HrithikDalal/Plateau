import Foundation
import Testing

/// "Apps using significant energy", from `top`'s power column (read-only, no privileges).
@Suite("Energy use per app")
@MainActor
struct EnergyUsageTests {
    /// Two samples, as `top -l 2` prints them; the first sample's power is always zero.
    let output = """
    Processes: 612 total, 3 running, 609 sleeping, 2950 threads
    Load Avg: 2.01, 1.90, 1.85

    PID    COMMAND          POWER
    701    syspolicyd       0.0
    604    WindowServer     0.0

    Processes: 612 total, 3 running, 609 sleeping, 2950 threads

    PID    COMMAND          POWER
    701    syspolicyd       10.7
    65212  top              9.4
    604    WindowServer     7.1
    888    Google Chrome He 5.6
    977    cloudd           0.4
    garbage line
    """

    @Test func readsTheLastSampleSkipsTopItselfAndKeepsNamesWithSpaces() {
        let rows = EnergyUsage.parse(output, excludingPID: 65212)
        #expect(rows.map(\.pid) == [701, 604, 888, 977])
        #expect(rows.first?.impact == 10.7, "the second sample, not the first (all zero)")
        #expect(rows.first { $0.pid == 888 }?.command == "Google Chrome He")
    }

    @Test func nothingParsableGivesAnEmptyList() {
        #expect(EnergyUsage.parse("").isEmpty)
        #expect(EnergyUsage.parse("PID COMMAND POWER\nnot a row").isEmpty)
        #expect(EnergyUsage.parse("PID COMMAND POWER\n12 x -3\n13 y nan").isEmpty, "negative and non-finite scores are dropped")
    }

    @Test func significantMeansAtLeastOneHighestFirstAtMostSix() {
        let rows = (1...10).map { ProcessEnergy(pid: Int32($0), command: "p\($0)", impact: Double($0) * 0.5) }
        let shown = EnergyUsage.significant(rows)
        #expect(shown.count == 6)
        #expect(shown.first?.impact == 5.0 && shown.allSatisfy { $0.impact >= 1 })
        #expect(shown.map(\.impact) == shown.map(\.impact).sorted(by: >))
    }

    @Test func theArgumentsOnlyReport() {
        let args = EnergyUsage.topArguments()
        #expect(args.contains("-l") && args.contains("power"))
        #expect(!args.contains { $0.hasPrefix("-k") || $0 == "-pid" }, "nothing that signals or targets a process")
    }

    @Test func readsAtMostEveryThirtySecondsAndOneBadReadKeepsTheList() {
        var results: [EnergyReading] = [.rows([ProcessEnergy(pid: 1, command: "Mail", impact: 3)]), .failed("top took too long")]
        var reads = 0
        let m = EnergyMonitor(read: { reads += 1; return results.removeFirst() }, nameFor: { ($0.command, true) })
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        m.refresh(now: t0)
        #expect(m.users.map(\.name) == ["Mail"] && m.problem == nil)
        m.refresh(now: t0.addingTimeInterval(10))
        #expect(reads == 1, "too soon")
        m.refresh(now: t0.addingTimeInterval(31))
        #expect(reads == 2)
        #expect(m.users.map(\.name) == ["Mail"], "the last good list stays")
        #expect(m.problem == "Couldn't read energy use: top took too long.")
    }

    @Test func theMatrixCallsItApproximate() {
        let fixed = AppModel.withEnergyFeature([FeatureStatus(name: "Apps using significant energy", state: .notImplemented, detail: "x"),
                                                FeatureStatus(name: "Power flow", state: .approximate, detail: "y")])
        #expect(fixed[0].state == .approximate)
        #expect(fixed[0].technical?.contains("top") == true)
        #expect(fixed[1].detail == "y")
    }

    @Test func theSimulatorShowsAPretendListAndTestsReadTheirHook() {
        let sim = AppModel(launchMode: .simulationOnly, persist: false)
        sim.energy.refresh(now: Date())
        #expect(sim.energy.users.first?.name == "Web browser")
        let mac = FakeMac()
        var hooks = mac.hooks
        hooks.readEnergy = { .rows([ProcessEnergy(pid: 5, command: "Music", impact: 2.5)]) }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.energy.refresh(now: Date())
        #expect(model.energy.users.map(\.name) == ["Music"])
    }
}
