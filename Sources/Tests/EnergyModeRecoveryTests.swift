import Foundation
import Testing

/// Architect r1 M2 and engineer r1 minor 1: High Power that Plateau set is always put back when the rules
/// no longer want it, through link blips, failed pmset runs, a relaunch, and the rules being switched off.
@Suite("High Power rules: Plateau's High is always put back")
@MainActor
struct EnergyModeRecoveryTests {
    func start(_ mac: FakeMac, storage: AppModel.Storage? = nil) -> AppModel {
        let model = storage.map { AppModel(launchMode: .normal, persist: true, hooks: mac.hooks, storage: $0) }
            ?? AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        return model
    }

    /// Plugged into a strong charger with a cool battery: the rules set High.
    func pluggedInHigh(_ mac: FakeMac, _ model: AppModel) async {
        mac.cablePluggedIn = false
        mac.temperatureC = 31
        model.energyModeRules.enabled = true
        mac.run(10, model: model)
        mac.cablePluggedIn = true
        mac.adapterWatts = 140
        mac.run(10, model: model)
        await drainMain()
    }

    @Test func aHeatCrossingDuringALinkBlipIsActedOnAfter() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        let model = start(mac)
        await pluggedInHigh(mac, model)
        #expect(mac.energyMode[.charger] == .high && model.energyModeSetHigh)
        mac.helperDown = true
        mac.temperatureC = 43
        mac.run(40, model: model)
        await drainMain()
        mac.helperDown = false
        mac.run(60, model: model)
        await drainMain()
        #expect(mac.energyMode[.charger] == .automatic)
        #expect(!model.energyModeSetHigh)
    }

    @Test func aFailedChangeIsSentAgain() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = start(mac)
        await pluggedInHigh(mac, model)
        mac.energyModeExitStatus = 1
        mac.temperatureC = 43
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.energyMode[.charger] == .high, "pmset failed")
        #expect(model.lastActionMessage?.hasSuffix("Plateau tries again.") == true)
        mac.energyModeExitStatus = 0
        mac.run(40, every: 5, model: model)
        await drainMain()
        #expect(mac.energyMode[.charger] == .automatic)
        let automatics = mac.energyModeCalls.filter { $0.mode == .automatic }.count
        #expect(automatics >= 2 && automatics <= 3, "retried every 30 s, not every tick: \(automatics)")
    }

    @Test func switchingTheRulesOffPutsHighBack() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = start(mac)
        await pluggedInHigh(mac, model)
        model.energyModeRules.enabled = false
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.energyMode[.charger] == .automatic && !model.energyModeSetHigh)
    }

    @Test func aRelaunchWhileWarmPutsHighBack() async throws {
        let store = MemoryStateStore()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-energy-\(UUID().uuidString)")
        let storage = AppModel.Storage(defaults: store, historyDirectory: dir)
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let first = start(mac, storage: storage)
        await pluggedInHigh(mac, first)
        #expect(first.energyModeSetHigh)
        // Plateau quits; the battery warms up; Plateau opens again, still plugged in.
        mac.temperatureC = 43
        let second = start(mac, storage: storage)
        #expect(second.energyModeSetHigh, "saved")
        mac.run(10, model: second)
        await drainMain()
        #expect(mac.energyMode[.charger] == .automatic && !second.energyModeSetHigh)
    }

    /// Engineer r1 minor 1: plugging in while the link is in error is acted on once it's back (the
    /// engine is held through the outage, not reset, so the plug-in is still a transition).
    @Test func aPlugInDuringALinkBlipIsActedOnAfter() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode[.charger] = .automatic
        mac.cablePluggedIn = false
        mac.temperatureC = 31
        let model = start(mac)
        model.energyModeRules.enabled = true
        mac.run(10, model: model)
        mac.helperDown = true
        mac.run(40, model: model)
        await drainMain()
        #expect(model.helper != .connected, "the link has noticed the outage")
        mac.cablePluggedIn = true
        mac.adapterWatts = 140
        mac.run(30, model: model)
        await drainMain()
        mac.helperDown = false
        mac.run(60, model: model)
        await drainMain()
        #expect(mac.energyMode[.charger] == .high)
    }

    @Test func nothingIsPutBackThatPlateauDidntSet() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        mac.energyMode[.charger] = .high          // set by hand
        mac.temperatureC = 43
        mac.adapterWatts = 140
        let model = start(mac)
        model.energyModeRules.enabled = true
        mac.run(60, model: model)
        await drainMain()
        #expect(mac.energyModeCalls.isEmpty, "the first reading only records; High set by hand stays")
    }
}
