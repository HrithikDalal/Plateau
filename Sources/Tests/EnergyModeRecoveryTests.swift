import Foundation
import Testing

/// Architect r1 M2 and engineer r1 minor 1: High Power that Plateau set is always put back when the rules
/// no longer want it, through link blips, failed pmset runs, a relaunch, and the rules being switched off.
@Suite("High Power rules: Plateau's High is always put back")
@MainActor
struct EnergyModeRecoveryTests {
    /// `reads`: macOS's Energy Mode is read from the fake (`pmset -g custom`), as the app reads it.
    func start(_ mac: FakeMac, storage: AppModel.Storage? = nil, reads: Bool = false) -> AppModel {
        var hooks = mac.hooks
        if reads { hooks.readEnergyModes = { [unowned mac] in EnergyModeReading(battery: mac.energyMode[.battery], charger: mac.energyMode[.charger]) } }
        let model = storage.map { AppModel(launchMode: .normal, persist: true, hooks: hooks, storage: $0) }
            ?? AppModel(launchMode: .normal, persist: false, hooks: hooks)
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

    // MARK: Only Plateau's own High is put back

    /// Low Power turned on from Plateau over its own High: the charger isn't on Plateau's High any more,
    /// so switching the rules off leaves the Low Power (even with no reading to tell).
    @Test func lowPowerChosenInPlateauIsNotUndoneByThePutBack() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        mac.energyMode[.charger] = .automatic
        let model = start(mac)
        await pluggedInHigh(mac, model)
        #expect(mac.energyMode[.charger] == .high && model.energyModeSetHigh)
        model.setLowPowerMode(true)
        await drainMain()
        #expect(mac.energyMode[.charger] == .low && !model.energyModeSetHigh)
        model.energyModeRules.enabled = false
        mac.run(60, model: model)
        await drainMain()
        #expect(mac.energyMode[.charger] == .low, "\(mac.energyModeCalls)")
    }

    /// A put-back still being retried gives way to Low Power turned on from Plateau meanwhile.
    @Test func aPutBackStillWaitingGivesWayToLowPowerChosenInPlateau() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        mac.energyMode[.charger] = .automatic
        let model = start(mac)
        await pluggedInHigh(mac, model)
        mac.energyModeExitStatus = 1
        model.energyModeRules.enabled = false          // the put-back fails and waits
        mac.run(10, model: model)
        await drainMain()
        #expect(model.energyModePending == EnergyModeChange(.automatic, .charger))
        mac.energyModeExitStatus = 0
        model.setLowPowerMode(true)
        await drainMain()
        mac.run(120, model: model)
        await drainMain()
        #expect(mac.energyMode[.charger] == .low, "\(mac.energyModeCalls)")
        #expect(model.energyModePending == nil && !model.energyModeSetHigh)
    }

    /// Plateau's High saved, then Low Power chosen in System Settings while Plateau was closed: a relaunch
    /// with the battery warm reads it and leaves it.
    @Test func aModeChosenInSystemSettingsIsLeftAfterARelaunch() async throws {
        let storage = AppModel.Storage(defaults: MemoryStateStore(),
                                       historyDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("plateau-energy-\(UUID().uuidString)"))
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        mac.energyMode[.charger] = .automatic
        let first = start(mac, storage: storage, reads: true)
        await pluggedInHigh(mac, first)
        #expect(first.energyModeSetHigh)
        mac.energyMode[.charger] = .low
        mac.temperatureC = 43
        let second = start(mac, storage: storage, reads: true)
        mac.run(30, model: second)
        await drainMain()
        #expect(mac.energyMode[.charger] == .low, "\(mac.energyModeCalls)")
        #expect(!second.energyModeSetHigh, "not Plateau's any more")
    }

    /// Changed in System Settings a moment ago, after the last once-a-minute reading: macOS is read again
    /// before anything is put back.
    @Test func aModeChosenInSystemSettingsAMomentAgoIsLeft() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        mac.energyMode[.charger] = .automatic
        let model = start(mac, reads: true)
        await pluggedInHigh(mac, model)
        mac.run(10, model: model)
        #expect(model.energyModeReading?.charger == .high)
        mac.energyMode[.charger] = .low
        model.energyModeRules.enabled = false
        mac.run(30, model: model)
        await drainMain()
        #expect(mac.energyMode[.charger] == .low, "\(mac.energyModeCalls)")
    }

    /// The charger already on High Power (this Mac's own setting): the rules' High changes nothing, so
    /// switching them off doesn't put Automatic over it.
    @Test func aHighAlreadyThereIsNotPutBack() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        mac.energyMode[.charger] = .high
        let model = start(mac, reads: true)
        await pluggedInHigh(mac, model)
        #expect(mac.energyModeCalls == [EnergyModeChange(.high, .charger)])
        #expect(!model.energyModeSetHigh)
        model.energyModeRules.enabled = false
        mac.run(60, model: model)
        await drainMain()
        #expect(mac.energyMode[.charger] == .high && mac.energyModeCalls.count == 1, "\(mac.energyModeCalls)")
    }

    /// The put-back decides only on a reading started after Plateau's last change and after the put-back
    /// was wanted; read and nothing reported puts back, as before readings existed.
    @Test func thePutBackDecidesOnlyOnAReadingTakenSince() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let low = EnergyModeReading(battery: .automatic, charger: .low)
        let high = EnergyModeReading(battery: .automatic, charger: .high)
        #expect(AppModel.putBack(.high, on: .charger, low, startedAt: t, changedAt: t + 1, wantedSince: t) == .waitForReading,
                "read before Plateau's High was confirmed: it can't say the High is gone")
        #expect(AppModel.putBack(.high, on: .charger, low, startedAt: t + 5, changedAt: t, wantedSince: t + 10) == .waitForReading)
        #expect(AppModel.putBack(.high, on: .charger, nil, startedAt: nil, changedAt: .distantPast, wantedSince: t) == .waitForReading)
        #expect(AppModel.putBack(.high, on: .charger, low, startedAt: t + 10, changedAt: t, wantedSince: t + 10) == .dropMark)
        #expect(AppModel.putBack(.high, on: .charger, high, startedAt: t + 10, changedAt: t, wantedSince: t + 10) == .send)
        #expect(AppModel.putBack(.high, on: .charger, EnergyModeReading(), startedAt: t + 10, changedAt: t, wantedSince: t) == .send)
        #expect(AppModel.putBack(.high, on: .charger, nil, startedAt: t + 10, changedAt: t, wantedSince: t) == .send)
        let battery = EnergyModeReading(battery: .low, charger: .high)
        #expect(AppModel.putBack(.low, on: .battery, battery, startedAt: t + 10, changedAt: t, wantedSince: t) == .send,
                "the low-battery rule's Low is judged on the battery's reading")
        #expect(AppModel.putBack(.low, on: .battery, high, startedAt: t + 10, changedAt: t, wantedSince: t) == .dropMark)
    }
}
