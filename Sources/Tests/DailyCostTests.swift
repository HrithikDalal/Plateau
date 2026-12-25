import Foundation
import Testing

/// What the app writes and computes all day, counted.
@Suite("Cost of a day")
@MainActor
struct DailyCostTests {
    private func week(endingAt end: Date) -> BatteryHistory {
        var h = BatteryHistory()
        for i in 0..<10_080 {
            h.record(BatterySnapshot(timestamp: end.addingTimeInterval(Double(i - 10_080) * 60), percent: 60 + i % 20, isPluggedIn: true, isCharging: false,
                                     voltageMV: 12_000 + i % 311, amperageMA: (i * 37) % 4000 - 2000, temperatureC: 29.13 + Double(i % 97) / 13,
                                     cycleCount: 100, designCapacityMAh: 8579, fullChargeCapacityMAh: 8200, systemPowerW: 7.123456789 + Double(i % 53) / 7))
        }
        return h
    }

    /// A day's history writes stay small, and nothing recorded is lost if Plateau is killed.
    @Test func aDayOfHistoryIsntRewrittenEveryFiveMinutes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = AppModel.Storage(defaults: MemoryStateStore(), historyDirectory: dir)
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, hooks: mac.hooks, storage: storage)
        model.realHistory = week(endingAt: mac.now)
        model.start()
        func files() -> [String: (Date, Int)] {
            var out: [String: (Date, Int)] = [:]
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let a = try? FileManager.default.attributesOfItem(atPath: dir.path + "/" + name)
                out[name + "#\(a?[.systemFileNumber] ?? 0)"] = (Date(), a?[.size] as? Int ?? 0)      // each atomic write is a new file
            }
            return out
        }
        var written = 0, before = files()
        mac.run(86_400, every: 60, model: model) {
            let now = files()
            for (k, v) in now where before[k] == nil { written += v.1 }
            before = now
        }
        #expect(written < 40_000_000)
        // Killed now: no shutdown. The next launch has every sample but those of the last five minutes.
        let recorded = model.realHistory
        let next = AppModel(launchMode: .normal, hooks: mac.hooks, storage: storage)
        let missing = recorded.samples.count - next.realHistory.samples.filter { $0.timestamp >= recorded.samples[0].timestamp }.count
        #expect((0...6).contains(missing), "missing \(missing)")
        #expect(next.realHistory.samples.map(\.timestamp) == next.realHistory.samples.map(\.timestamp).sorted())
        // Quitting leaves everything in the one file, as before.
        model.shutdown()
        let file = try JSONDecoder().decode(BatteryHistory.self, from: Data(contentsOf: dir.appendingPathComponent("history.json")))
        #expect(file.samples.last == model.realHistory.samples.last && file.samples.count == model.realHistory.samples.count)
    }

    /// Quit and opened again at once: the new copy reads the old one's last save when that has quit.
    @Test func loadingAgainTakesTheLastSave() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = AppModel.Storage(defaults: MemoryStateStore(), historyDirectory: dir)
        let mac = FakeMac()
        let old = AppModel(launchMode: .normal, hooks: mac.hooks, storage: storage)
        old.start()
        mac.run(1200, every: 60, model: old)
        let new = AppModel(launchMode: .normal, hooks: mac.hooks, storage: storage)     // before the old one saved
        old.addTask(ScheduledTask(action: .topUp, start: mac.now + 9000, rule: .daily))
        mac.run(120, every: 60, model: old)
        old.shutdown()
        new.load()
        #expect(new.tasks == old.tasks)
        #expect(new.realHistory == old.realHistory)
        #expect(new.unsavedHistory.isEmpty)
    }

    /// A steady battery saves the settings only with the five-minute save, not at every reading.
    @Test(arguments: [(80, true, false, 0), (60, true, true, 3000), (60, false, false, -900)])
    func aSteadyHourSavesOnlyEveryFiveMinutes(_ percent: Int, _ plugged: Bool, _ charging: Bool, _ amps: Int) {
        final class Counting: StateStore { var sets = 0; var v: [String: Any] = [:]
            func data(forKey key: String) -> Data? { v[key] as? Data }
            func set(_ value: Any?, forKey key: String) { v[key] = value; sets += 1 } }
        let store = Counting(), dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: FakeMacOSLimit())
        mac.level.percent = percent; mac.cablePluggedIn = plugged; mac.charging = charging; mac.amperageMA = amps; mac.temperatureC = 30
        let model = AppModel(launchMode: .normal, hooks: mac.hooks, storage: .init(defaults: store, historyDirectory: dir))
        model.start(); mac.run(600, model: model)
        store.sets = 0
        mac.run(3600, model: model)
        #expect(store.sets <= 12, "\(store.sets) saves in an hour")
    }
}
