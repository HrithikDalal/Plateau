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

    /// Architect r2 minor 3 / engineer r2 minor 4: a pmset that always fails isn't run for good.
    @Test func aChangeThatAlwaysFailsIsGivenUpAfterFiveTries() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = start(mac)
        await pluggedInHigh(mac, model)
        let before = mac.energyModeCalls.count
        mac.energyModeExitStatus = 1
        mac.temperatureC = 43
        for _ in 0..<6 { mac.run(30, model: model); await drainMain() }    // past the fifth try
        #expect(model.lastActionMessage?.contains("tries again every 5 minutes") == true, "said once it slows down")
        for _ in 0..<54 { mac.run(30, model: model); await drainMain() }   // 30 minutes in all
        let tries = mac.energyModeCalls.count - before
        // Five quick tries, then putting High back is tried every 5 minutes (architect r3 minor 2).
        #expect(tries > AppModel.energyModeMaxTries && tries <= AppModel.energyModeMaxTries + 6, "\(tries) pmset runs in 30 minutes")
        // A new situation tries again.
        mac.energyModeExitStatus = 0
        mac.cablePluggedIn = false
        mac.run(10, model: model); await drainMain()
        mac.cablePluggedIn = true
        mac.run(10, model: model); await drainMain()
        #expect(mac.energyMode[.charger] == .automatic, "too warm: Automatic, once it works again")
    }

    @Test func aHighPlateauSetIsPutBackOnceItWorksAgainWithoutANewSituation() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = start(mac)
        await pluggedInHigh(mac, model)
        mac.energyModeExitStatus = 1
        model.energyModeRules.enabled = false          // put back to Automatic, which fails
        for _ in 0..<8 { mac.run(30, model: model); await drainMain() }
        #expect(model.energyModeSetHigh, "still High: every try failed")
        mac.energyModeExitStatus = 0                   // works again; no plug-in, no temperature change
        for _ in 0..<12 { mac.run(30, model: model); await drainMain() }
        #expect(mac.energyMode[.charger] == .automatic, "put back within the slow retry")
        #expect(!model.energyModeSetHigh)
    }

    @Test func aHighStillWaitingIsDroppedWhenTheRulesGoOff() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = start(mac)
        mac.cablePluggedIn = false
        mac.temperatureC = 31
        model.energyModeRules.enabled = true
        mac.run(10, model: model); await drainMain()
        mac.energyModeExitStatus = 1                  // the High fails and waits
        mac.cablePluggedIn = true
        mac.adapterWatts = 140
        mac.run(10, model: model); await drainMain()
        #expect(model.energyModePending?.mode == .high)
        model.energyModeRules.enabled = false
        mac.energyModeExitStatus = 0
        mac.run(120, model: model); await drainMain()
        // macOS's own charger setting here is already High (the fake starts as this Mac does), so the
        // check is what Plateau sent: the one High that failed, and nothing after the rules went off.
        #expect(mac.energyModeCalls == [EnergyModeChange(.high, .charger)])
        #expect(model.energyModePending == nil)
    }
}
