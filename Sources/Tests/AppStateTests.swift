import Foundation
import Testing

/// An in-memory stand-in for UserDefaults: nothing is written to disk.
final class MemoryStateStore: StateStore {
    var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

private func tempHistoryDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("plateau-app-\(UUID().uuidString)", isDirectory: true)
}

@MainActor
private func launch(_ mac: FakeMac, prefs: FakeMacOSLimit? = nil, storage: AppModel.Storage? = nil) -> AppModel {
    var hooks = mac.hooks
    if let prefs { hooks.readSystemLimit = { prefs.limitReading } }
    let model = AppModel(launchMode: .normal, persist: storage != nil, hooks: hooks, storage: storage)
    model.start()
    return model
}

/// Nothing started in the simulator reaches the real Mac.
@Suite("Simulator and real Mac stay apart")
@MainActor
struct SimulatorSeparationTests {
    @Test func aDischargeStartedInTheSimulatorNeverRunsOnTheRealMac() {
        let mac = FakeMac()
        let model = launch(mac)
        model.simulation = true
        model.startDischarge(to: 40)
        #expect(model.controller.manualDischargeTarget == 40, "running on the synthetic battery")
        model.simulation = false
        mac.run(30, model: model)
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(!mac.smc.writes.contains { $0.key == "CHIE" && $0.bytes == [0x08] }, "the real charger was never switched off")
    }

    @Test func topUpAndCalibrationStartedInTheSimulatorDontLiftTheRealLimit() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let model = launch(mac, prefs: prefs)
        model.simulation = true
        model.toggleTopUp()
        model.startCalibration()
        model.simulation = false
        mac.run(30, model: model)
        #expect(prefs.writes.isEmpty, "macOS's limit untouched")
        #expect(!model.controller.topUpActive && model.controller.calibration == nil)
    }

    /// The reverse direction: a real lift ends on entering the simulator, where nothing would put it back.
    /// With no helper to do it, it stays on record until the simulator is left.
    @Test func aRealLiftIsPutBackOnEnteringTheSimulatorOrAfterIt() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let model = launch(mac, prefs: prefs)
        model.toggleTopUp()
        #expect(prefs.values.limit == 100)
        model.simulation = true
        #expect(prefs.values.limit == 80 && model.controller.macOSLimitLiftedFrom == nil)
        model.simulation = false
        mac.run(10, model: model)
        model.toggleTopUp()
        mac.helperDown = true
        model.simulation = true
        #expect(prefs.values.limit == 100 && model.controller.macOSLimitLiftedFrom == 80, "still on record")
        mac.helperDown = false
        model.simulation = false
        mac.run(70, model: model)
        #expect(prefs.values.limit == 80 && model.controller.macOSLimitLiftedFrom == nil)
    }

    /// The Low Power rules tried on the pretend battery: its unplug and low level aren't a change of the
    /// real Mac's situation, so going back changes nothing real (the battery's Low Power is the user's).
    @Test func lowPowerRulesTriedInTheSimulatorDontActOnTheRealMac() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .low, .charger: .automatic]
        let model = launch(mac)
        var rules = LowPowerRules(); rules.enabled = true; rules.onCharger = .turnOn; rules.onBattery = .leave; rules.lowPercent = 20
        model.lowPowerRules = rules
        mac.run(15, model: model)
        await drainMain()
        model.simulation = true
        model.sim.pluggedIn = false
        model.sim.charge = 15
        mac.run(15, model: model)
        await drainMain()
        #expect(model.sim.lowPowerMode, "the rules drive the pretend battery")
        model.simulation = false
        mac.run(30, model: model)
        await drainMain()
        #expect(mac.energyModeCalls.isEmpty, "\(mac.energyModeCalls)")
        #expect(mac.energyMode == [.battery: .low, .charger: .automatic])
    }

    /// A rule's change is sent on the next turn of the main queue: if the side changes before then, it
    /// is dropped, never sent to the other side.
    @Test func aRuleChangeQueuedInTheSimulatorIsDroppedOnLeavingIt() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.energyMode = [.battery: .automatic, .charger: .automatic]
        let model = launch(mac)
        var rules = LowPowerRules(); rules.enabled = true; rules.onCharger = .leave; rules.onBattery = .turnOn
        model.lowPowerRules = rules
        mac.run(15, model: model)
        model.simulation = true
        mac.run(10, model: model)
        model.sim.pluggedIn = false
        model.tick()                       // the pretend unplug: "On battery: On" is queued
        model.simulation = false           // before the queue runs
        await drainMain()
        mac.run(15, model: model)
        await drainMain()
        #expect(mac.energyModeCalls.isEmpty, "\(mac.energyModeCalls)")
        #expect(!model.sim.lowPowerMode, "nor applied to the pretend battery after leaving it")
    }

    /// Quitting while simulating sends the helper nothing from the simulator: only a reset.
    @Test func quittingWhileSimulatingKeepsNothing() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 40
        var requests: [HelperRequest] = []
        var hooks = mac.hooks
        let send = hooks.sendToHelper
        hooks.sendToHelper = { r, done in requests.append(r); send(r, done) }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        model.sim = SimulatedBattery(charge: 90, pluggedIn: true)
        model.simulation = true
        mac.run(10, model: model)
        #expect(!model.requested.allowCharging, "the simulator holds its limit")
        requests.removeAll()
        model.shutdown()
        #expect(requests.last?.command == .reset, "nothing from the simulator is kept")
        #expect(!requests.contains { $0.state?.adapterEnabled == false })
    }
}

@Suite("Top up: macOS reports 100% as no limit")
@MainActor
struct LiftReportedAsNoLimitTests {
    /// If macOS reports "no limit" after Plateau writes 100%, Top up must still put the limit back.
    @Test func aLiftThatMacOSReportsAsNoLimitIsStillPutBack() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let model = launch(mac, prefs: prefs)
        model.toggleTopUp()
        prefs.reported = nil                        // macOS shows 100% as "no limit"
        mac.run(70, model: model)
        model.toggleTopUp()
        #expect(prefs.values == MCLValues(featureState: 1, limit: 80))
        #expect(model.controller.macOSLimitLiftedFrom == nil)
    }
}

/// What has to survive a relaunch, through a real save and load.
@Suite("Relaunch: saved and loaded")
@MainActor
struct RelaunchTests {
    let storage = AppModel.Storage(defaults: MemoryStateStore(), historyDirectory: tempHistoryDir())

    @Test func aLiftInProgressIsPutBackAfterARelaunch() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let first = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let before = launch(first, prefs: prefs, storage: storage)
        before.toggleTopUp()
        #expect(prefs.values.limit == 100)
        before.persist()                             // quit during Top up
        let second = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let after = launch(second, prefs: prefs, storage: storage)
        #expect(after.controller.macOSLimitLiftedFrom == 80 && after.controller.topUpActive)
        after.toggleTopUp()
        #expect(prefs.values.limit == 80, "the relaunched app still puts the limit back")
    }

    @Test func aDischargeInProgressIsStillThereAfterARelaunch() {
        let mac = FakeMac()
        let before = launch(mac, storage: storage)
        before.startDischarge(to: 77)
        before.persist()
        let mac2 = FakeMac()
        let after = launch(mac2, storage: storage)
        #expect(after.controller.manualDischargeTarget == 77)
    }

    @Test func aSimulatorSessionIsResumedAsItWas() {
        let mac1 = FakeMac(), mac2 = FakeMac()
        let before = launch(mac1, storage: storage)
        before.simulation = true
        before.startDischarge(to: 40)
        before.persist()
        let after = launch(mac2, storage: storage)
        #expect(after.simulation && after.controller.manualDischargeTarget == 40, "loading isn't a switch between simulator and real")
    }

    @Test func aSleepThatWasPendingIsNotCarriedOver() {
        let mac1 = FakeMac(), mac2 = FakeMac()
        let before = launch(mac1, storage: storage)
        before.controller.sleepPending = true
        before.persist()
        let after = launch(mac2, storage: storage)
        #expect(!after.controller.sleepPending)
    }

    /// macOS can stop reporting its Charge Limit on battery. A launch on battery during that silence
    /// goes by the reading saved at the last charge, and says so.
    @Test func aLaunchOnBatteryWhileMacOSIsSilentUsesTheLimitSavedOnTheCharger() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let first = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        let before = launch(first, prefs: prefs, storage: storage)
        first.run(10, model: before)
        #expect(before.macOSLimit == 80 && before.lastReportedLimit?.limit == 80)

        let second = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        second.cablePluggedIn = false                 // macOS is silent on battery (the fake always is)
        let after = launch(second, prefs: prefs, storage: storage)
        second.run(10, model: after)
        #expect(after.macOSLimit == 80 && after.limitHeldByMacOS && after.macOSLimitFromEarlierReport)
        #expect(after.notices.contains { $0.contains("goes by the last limit it reported: 80%") })
        #expect(!after.notices.contains { $0.contains("will read it when you plug in") })
        second.cablePluggedIn = true
        second.run(70, model: after)
        #expect(after.macOSLimit == 80 && !after.macOSLimitFromEarlierReport)
        #expect(!after.notices.contains { $0.contains("isn't reporting its Charge Limit") })
        withExtendedLifetime(first) {}
    }

    @Test func aLimitChangedOnTheChargerReplacesTheSavedOne() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let first = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        let before = launch(first, prefs: prefs, storage: storage)
        first.run(10, model: before)
        prefs.values = MCLValues(featureState: 1, limit: 90)
        prefs.notifyChanged()                         // changed in System Settings
        first.run(70, model: before)
        #expect(before.lastReportedLimit?.limit == 90)

        let second = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        second.cablePluggedIn = false
        let after = launch(second, prefs: prefs, storage: storage)
        second.run(10, model: after)
        #expect(after.macOSLimit == 90)
        withExtendedLifetime(first) {}
    }

    /// One field that doesn't decode doesn't lose the lifted-limit record.
    @Test func aDamagedControllerFieldKeepsTheLiftRecord() throws {
        let json = #"{"controller":{"macOSLimitLiftedFrom":85,"heat":"not an object","futureField":[1,2,3]},"simulation":false}"#
        (storage.defaults as! MemoryStateStore).values["plateau.state"] = Data(json.utf8)
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: true, hooks: mac.hooks, storage: storage)
        #expect(model.controller.macOSLimitLiftedFrom == 85)
        #expect(model.controller.heat == HeatProtection())
    }
}

/// E: `plateau://` links can come from any app or web page.
@Suite("Links ask before they change charging")
@MainActor
struct LinkConfirmationTests {
    @Test func aDischargeLinkRunsOnlyWhenAllowed() {
        let mac = FakeMac()
        let model = launch(mac)
        var asked: [String] = []
        model.confirmLink = { asked.append($0); return false }
        model.handle(url: URL(string: "plateau://discharge/40")!)
        #expect(asked == ["Discharge the battery to 40%"])
        #expect(model.controller.manualDischargeTarget == nil && !mac.chargerOff)
        model.confirmLink = { _ in true }
        model.handle(url: URL(string: "plateau://discharge/40")!)
        #expect(model.controller.manualDischargeTarget == 40)
    }

    @Test func stoppingAndKeepAwakeDontAsk() {
        let mac = FakeMac()
        let model = launch(mac)
        model.confirmLink = { _ in Issue.record("asked"); return false }
        model.handle(url: URL(string: "plateau://stop")!)
        model.handle(url: URL(string: "plateau://awake/off")!)
    }

    @Test func withoutAnAnswerNothingHappens() {
        let mac = FakeMac()
        let model = launch(mac)
        model.handle(url: URL(string: "plateau://topup")!)
        #expect(!model.controller.topUpActive)
    }
}

