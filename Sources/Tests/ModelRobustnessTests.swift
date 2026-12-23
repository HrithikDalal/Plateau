import Foundation
import Testing

@Suite("App model: robustness (review 2026-12-20)")
@MainActor
struct ModelRobustnessTests {
    func storage() -> AppModel.Storage {
        AppModel.Storage(defaults: MemoryStateStore(), historyDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("plateau-robust-\(UUID().uuidString)", isDirectory: true))
    }

    func launch(_ mac: FakeMac, _ storage: AppModel.Storage, mode: LaunchMode = .normal) -> AppModel {
        let model = AppModel(launchMode: mode, persist: true, hooks: mac.hooks, storage: storage)
        model.start()
        return model
    }

    @Test func aStoppedDischargeStaysStoppedAfterAKill() {
        let mac = FakeMac(); let store = storage()
        let first = launch(mac, store)
        mac.run(10, model: first)
        first.startDischarge(to: 70)
        mac.run(400, model: first)                // the 5-minute save has run with the discharge on
        first.stopDischarge()
        mac.run(10, model: first)
        // No quit, no persist(): as after a crash or `kill -9`.
        let again = launch(mac, store)
        #expect(again.controller.manualDischargeTarget == nil, "a stopped discharge must not resume")
    }

    @Test func oneUnreadableTaskKeepsTheRestAndACopy() throws {
        let mac = FakeMac(); let store = storage()
        let first = launch(mac, store)
        first.addTask(ScheduledTask(action: .topUp, start: t0Date, rule: .daily))
        first.addTask(ScheduledTask(action: .setChargeLimit(85), start: t0Date, rule: .daily))
        first.updateInterval = 7
        first.persist()
        let defaults = store.defaults
        let saved = try #require(defaults.data(forKey: "plateau.state"))
        var json = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        var tasks = try #require(json["tasks"] as? [[String: Any]])
        tasks[0]["action"] = ["aFutureAction": ["x": 1]]   // as a later version might save it
        json["tasks"] = tasks
        let edited = try JSONSerialization.data(withJSONObject: json)
        defaults.set(edited, forKey: "plateau.state")
        let again = launch(mac, store)
        #expect(again.tasks.count == 1 && again.tasks.first?.action == .setChargeLimit(85))
        #expect(defaults.data(forKey: AppModel.unreadableStateKey) == edited, "the original is kept")
        #expect(again.updateInterval == 7, "the rest of the state still loads")
    }

    /// UX #2: pretend readings never go into the real, saved history.
    @Test func theSimulatorKeepsItsOwnHistory() {
        let mac = FakeMac()
        let store = storage()
        let model = launch(mac, store)
        mac.run(180, every: 5, model: model)
        let real = model.realHistory.samples.count
        #expect(real > 0)
        model.simulation = true
        mac.run(180, every: 5, model: model)
        #expect(model.realHistory.samples.count == real, "nothing pretend in the real history")
        #expect(!model.history.samples.isEmpty, "the History page shows the simulator's own")
        // The fake Mac sits at 80%; the simulator starts at 64%: any other percentage is pretend.
        #expect(model.history.samples.contains { $0.percent != 80 })
        model.persist()
        model.simulation = false
        #expect(model.history.samples.allSatisfy { $0.percent == 80 })
        let again = launch(mac, store)
        #expect(again.realHistory.samples.count >= real)
        #expect(again.realHistory.samples.allSatisfy { $0.percent == 80 }, "and nothing pretend was saved")
    }

    /// UX #2: the schedule is the real battery's; it waits while simulating, as if the Mac were asleep.
    @Test func theScheduleWaitsWhileSimulating() {
        let mac = FakeMac()
        let model = launch(mac, storage())
        model.tasks = [ScheduledTask(action: .pauseCharging, start: mac.now + 60, rule: .once)]
        model.simulation = true
        mac.run(120, model: model)
        #expect(model.taskLog.isEmpty, "nothing ran against pretend data")
        model.simulation = false
        #expect(model.taskLog.count == 1, "due within the grace period: it runs on the real battery")
    }

    @Test func simulationOnlyNeverReachesTheHelper() {
        let mac = FakeMac()
        let model = launch(mac, storage(), mode: .simulationOnly)
        mac.run(60, model: model)
        model.startDischarge(to: 40)
        model.setLimit(85)
        model.toggleTopUp()
        mac.run(60, model: model)
        #expect(mac.sent.isEmpty)
        // The renderer's preview of a Mac whose limit Plateau can set, plus a scheduled limit task:
        // the display says "settable", and without the guard this reached the real helper.
        model.previewProbe = HardwareProbe(smcAvailable: true)
        model.previewMacOSLimitWritable = true
        model.perform(.setChargeLimit(90))
        #expect(mac.sent.isEmpty, "simulation-only never sends, whatever the preview shows")
        // Nor does quitting, even with a lift of macOS's limit on record (a quit from the simulator in
        // normal mode puts a real one back).
        model.controller.macOSLimitLiftedFrom = 80
        model.shutdown()
        #expect(mac.sent.isEmpty, "simulation-only sends nothing at quit")
    }
}

private let t0Date = Date(timeIntervalSince1970: 1_800_000_000)
