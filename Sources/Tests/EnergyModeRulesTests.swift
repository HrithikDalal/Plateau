import Foundation
import Testing

/// High Power Mode rules (protocol 3): on the charger, High Power with a strong enough charger and a
/// cool enough battery, otherwise Automatic; only on transitions; through the helper's `setEnergyMode`
/// (`pmset -b|-c powermode`, unverified), only with the policy's `powerMode` on.
@Suite("Energy Mode rules: what they decide (Core)")
@MainActor
struct EnergyModeRulesTests {
    func rules(watts: Int = 90, maxC: Int = 40) -> EnergyModeRules {
        var r = EnergyModeRules(); r.enabled = true; r.minimumChargerWatts = watts; r.maxBatteryTemperatureC = maxC
        return r
    }

    @Test func pmsetArgumentsNameOneSource() {
        #expect(PowerSourceScope.pmsetArguments(energyMode: .high, scope: .charger) == ["-c", "powermode", "2"])
        #expect(PowerSourceScope.pmsetArguments(energyMode: .automatic, scope: .battery) == ["-b", "powermode", "0"])
        #expect(PowerSourceScope.pmsetArguments(energyMode: .low, scope: .charger) == ["-c", "powermode", "1"])
        #expect(EnergyMode.allCases.map(\.rawValue) == [0, 1, 2])
    }

    @Test func offDoesNothingAndTheFirstReadingOnlyRecords() {
        var e = EnergyModeRuleEngine()
        #expect(e.step(EnergyModeRules(), pluggedIn: true, adapterWatts: 140, temperatureC: 30).isEmpty)
        #expect(e.lastSituation == nil)
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 30).isEmpty, "a mode set by hand stays")
        #expect(e.lastSituation == .chargerHigh)
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 30).isEmpty, "no change, no write")
    }

    @Test func plugInPicksHighOrAutomaticByTheChargerAndTheTemperature() {
        for (watts, temp, want) in [(140.0, 30.0, EnergyMode.high), (96, 30, .high), (60, 30, .automatic), (140, 41, .automatic)] {
            var e = EnergyModeRuleEngine()
            _ = e.step(rules(), pluggedIn: false, adapterWatts: nil, temperatureC: 30)
            #expect(e.step(rules(), pluggedIn: true, adapterWatts: watts, temperatureC: temp) == [EnergyModeChange(want, .charger)],
                    "\(watts) W at \(temp) °C")
            // Unplugging leaves the battery's own setting alone.
            #expect(e.step(rules(), pluggedIn: false, adapterWatts: nil, temperatureC: temp).isEmpty)
        }
    }

    @Test func theTemperatureCrossingTheThresholdActsOnceEachWayWithHysteresis() {
        var e = EnergyModeRuleEngine()
        _ = e.step(rules(), pluggedIn: false, adapterWatts: nil, temperatureC: 30)
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 35) == [EnergyModeChange(.high, .charger)])
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 39.9).isEmpty)
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 40) == [EnergyModeChange(.automatic, .charger)])
        // Hovering around the threshold doesn't flip it back and forth.
        for t in [39.5, 40.2, 38.5, 39.9, 38.1] {
            #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: t).isEmpty, "\(t) °C")
        }
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 37.9) == [EnergyModeChange(.high, .charger)])
    }

    /// Below the threshold means High: the 2 °C band applies only once the battery has reached it.
    @Test func justBelowTheThresholdIsHighAtPlugInAndOnAStrongerCharger() {
        var e = EnergyModeRuleEngine()
        _ = e.step(rules(), pluggedIn: false, adapterWatts: nil, temperatureC: 39)
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 39) == [EnergyModeChange(.high, .charger)])
        var weakFirst = EnergyModeRuleEngine()
        _ = weakFirst.step(rules(), pluggedIn: false, adapterWatts: nil, temperatureC: 39)
        #expect(weakFirst.step(rules(), pluggedIn: true, adapterWatts: 60, temperatureC: 39) == [EnergyModeChange(.automatic, .charger)])
        #expect(weakFirst.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 39) == [EnergyModeChange(.high, .charger)])
        // The first reading after launch at 39 °C records "High" too.
        var fresh = EnergyModeRuleEngine()
        _ = fresh.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 39)
        #expect(fresh.lastSituation == .chargerHigh)
    }

    /// A battery that reached the threshold (on battery, say) still counts as too warm until it is 2 °C
    /// below it, whatever the power source did meanwhile.
    @Test func aBatteryThatReachedTheThresholdStaysTooWarmUntilTwoDegreesBelow() {
        var e = EnergyModeRuleEngine()
        _ = e.step(rules(), pluggedIn: false, adapterWatts: nil, temperatureC: 41)
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 39) == [EnergyModeChange(.automatic, .charger)])
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 38.5).isEmpty)
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 37.9) == [EnergyModeChange(.high, .charger)])
        // An unknown temperature keeps what is known.
        _ = e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 40)
        #expect(e.tooWarm)
        _ = e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: nil)
        #expect(e.tooWarm)
        // Turning the rules off forgets it.
        _ = e.step(EnergyModeRules(), pluggedIn: true, adapterWatts: 140, temperatureC: nil)
        #expect(!e.tooWarm && e.lastSituation == nil)
    }

    @Test func missingReadingsNeverFlipTheMode() {
        var e = EnergyModeRuleEngine()
        _ = e.step(rules(), pluggedIn: false, adapterWatts: nil, temperatureC: 30)
        _ = e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: 30)
        // Plateau holds the charger off (a discharge): no rating, no decision.
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: nil, temperatureC: 30).isEmpty && e.lastSituation == .chargerHigh)
        // The temperature goes unreadable: the last situation stands.
        #expect(e.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: nil).isEmpty && e.lastSituation == .chargerHigh)
        // Plugging in with no temperature at all: never High.
        var f = EnergyModeRuleEngine()
        _ = f.step(rules(), pluggedIn: false, adapterWatts: nil, temperatureC: nil)
        #expect(f.step(rules(), pluggedIn: true, adapterWatts: 140, temperatureC: nil) == [EnergyModeChange(.automatic, .charger)])
    }

    @Test func savedRulesDecodeTolerantly() throws {
        let d = JSONDecoder()
        #expect(try d.decode(EnergyModeRules.self, from: Data("{}".utf8)) == EnergyModeRules())
        let odd = try d.decode(EnergyModeRules.self, from: Data(#"{"enabled":true,"minimumChargerWatts":100,"maxBatteryTemperatureC":70}"#.utf8))
        #expect(odd.enabled && odd.minimumChargerWatts == 90 && odd.maxBatteryTemperatureC == 45)
        let bad = try d.decode(EnergyModeRules.self, from: Data(#"{"enabled":"yes","minimumChargerWatts":200}"#.utf8))
        #expect(!bad.enabled && bad.minimumChargerWatts == 140)
    }

    @Test func theRulesEncodeAsFrozen() {
        var r = EnergyModeRules(); r.enabled = true; r.minimumChargerWatts = 140
        #expect(EncodingGoldenTests.canon(r) == #"{"enabled":true,"maxBatteryTemperatureC":40,"minimumChargerWatts":140}"#)
        #expect(EncodingGoldenTests.canon(HelperRequest(command: .setEnergyMode, energyMode: .high, energyModeSource: .charger))
                == #"{"command":"setEnergyMode","energyMode":2,"energyModeSource":"charger","protocolVersion":6}"#)
    }
}

@Suite("Energy Mode: the helper's command")
@MainActor
struct EnergyModeServiceTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-energy-\(UUID().uuidString)").path
    final class Calls { var all: [EnergyModeChange] = []; var status: Int32 = 0 }

    func make(_ policy: WritePolicy, calls: Calls) -> HelperService {
        let smc = FakeSMC.thisMac()
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: policy, policyNote: "",
                                store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false), batteryPercent: { 80 })
        return HelperService(controller: ctl, now: t0, setEnergyMode: { m, s in calls.all.append(EnergyModeChange(m, s)); return calls.status })
    }

    @Test func refusedWithThePolicyOffAndNothingRuns() {
        let calls = Calls()
        let r = make(WritePolicy(adapterControl: true), calls: calls)
            .process(HelperRequest(command: .setEnergyMode, energyMode: .high, energyModeSource: .charger), now: t0)
        #expect(!r.ok && r.error == HelperService.energyModeDisabled && calls.all.isEmpty)
    }

    @Test func oneNamedSourceAndAValueAreRequired() {
        let calls = Calls()
        let s = make(WritePolicy(powerMode: true), calls: calls)
        #expect(s.process(HelperRequest(command: .setEnergyMode, energyMode: .high), now: t0).error == "Missing power source")
        #expect(s.process(HelperRequest(command: .setEnergyMode, energyModeSource: .charger), now: t0).error == "Missing value")
        #expect(calls.all.isEmpty)
        // A mode outside 0-2 doesn't even decode.
        #expect((try? JSONDecoder().decode(HelperRequest.self, from: Data(#"{"command":"setEnergyMode","energyMode":3,"energyModeSource":"charger","protocolVersion":6}"#.utf8))) == nil)
    }

    @Test func allowedItRunsOnceForThatSourceAndReportsFailure() {
        let calls = Calls()
        let s = make(WritePolicy(powerMode: true), calls: calls)
        #expect(s.process(HelperRequest(command: .setEnergyMode, energyMode: .high, energyModeSource: .charger), now: t0).ok)
        #expect(calls.all == [EnergyModeChange(.high, .charger)])
        calls.status = 1
        let r = s.process(HelperRequest(command: .setEnergyMode, energyMode: .automatic, energyModeSource: .battery), now: t0)
        #expect(!r.ok && r.error == "pmset exited 1")
        #expect(s.energyModeGate(HelperRequest(command: .setEnergyMode, energyMode: .low, energyModeSource: .battery), uid: nil, now: t0)
                == .run(.low, .battery))
    }

    /// Architecture audit 4: the daemon carries a request out through `handle`, the same code `process`
    /// runs. The decision and the reply happen on the daemon's queue; `pmset` runs off it, so the
    /// watchdog and the rollback never wait for it.
    @Test func theDaemonsRouteRunsPmsetOffItsQueue() {
        let ctl = SMCController(smc: FakeSMC.thisMac(), probe: HardwareProber.probe(smc: FakeSMC.thisMac()),
                                policy: WritePolicy(powerMode: true), policyNote: "test",
                                store: HelperStateStore(path: NSTemporaryDirectory() + "plateau-route-\(UUID().uuidString).json", requireRootOwner: false),
                                batteryPercent: { 80 })
        var onQueue = false, trace: [String] = []
        let s = HelperService(controller: ctl, now: t0, setEnergyMode: { m, _ in trace.append("pmset \(m.title) \(onQueue ? "on" : "off") the queue"); return 0 })
        let queue: (() -> HelperService.Step) -> HelperService.Step = { work in
            onQueue = true
            defer { onQueue = false }
            trace.append("queue")
            return work()
        }
        let r = s.handle(HelperRequest(command: .setEnergyMode, energyMode: .low, energyModeSource: .battery), from: 501, now: { t0 }, onQueue: queue)
        #expect(r.ok && r.policy?.powerMode == true)
        #expect(trace == ["queue", "pmset Low Power off the queue", "queue"])
        // A refusal, and every other command, is one visit to the queue and runs nothing.
        trace = []
        let refused = s.handle(HelperRequest(command: .setEnergyMode, energyMode: .low), from: 501, now: { t0 }, onQueue: queue)
        #expect(!refused.ok && refused.error == "Missing power source")
        #expect(s.handle(HelperRequest(command: .status), from: 501, now: { t0 }, onQueue: queue).ok)
        #expect(trace == ["queue", "queue"])
    }

    @Test func anotherUsersPlateauCantChangeIt() {
        let calls = Calls()
        let s = make(WritePolicy(adapterControl: true, powerMode: true), calls: calls)
        _ = s.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)), from: 501, now: t0)
        let r = s.process(HelperRequest(command: .setEnergyMode, energyMode: .high, energyModeSource: .charger), from: 502, now: t0 + 1)
        #expect(r.error == HelperService.otherUserInControl && calls.all.isEmpty)
    }

    @Test func thePolicySwitchIsOffWhenAbsentAndNeedsItsStamp() throws {
        #expect(!(try JSONDecoder().decode(WritePolicy.self, from: Data(#"{"lowPowerMode":true}"#.utf8))).powerMode)
        let id = MachineIdentity(model: "Mac16,7", osBuild: "26C62")
        #expect(!WritePolicy.load(data: Data(#"{"powerMode":true}"#.utf8), ownerUID: 0, mode: 0o644, identity: id).0.powerMode)
        // Off, the new switches aren't written: a fresh policy encodes as before protocol 3.
        #expect(EncodingGoldenTests.canon(WritePolicy())
                == #"{"adapterControl":false,"evidence":{},"macOSChargeLimit":false,"verifiedOn":{}}"#)
    }
}

@Suite("Energy Mode rules, through the app")
@MainActor
struct EnergyModeModelTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        return model
    }

    @Test func plugInWithAStrongChargerAndACoolBatterySetsHighPower() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        mac.cablePluggedIn = false
        mac.temperatureC = 31
        let model = start(mac)
        var r = EnergyModeRules(); r.enabled = true; r.minimumChargerWatts = 90
        model.energyModeRules = r
        mac.run(10, model: model)
        mac.cablePluggedIn = true
        mac.adapterWatts = 140
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.energyModeCalls == [EnergyModeChange(.high, .charger)])
        mac.temperatureC = 41
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.energyModeCalls == [EnergyModeChange(.high, .charger), EnergyModeChange(.automatic, .charger)])
        mac.run(60, model: model)
        await drainMain()
        #expect(mac.energyModeCalls.count == 2, "only on transitions")
    }

    /// The simulator has no Energy Mode of its own (`canSwitchEnergyMode` is false there), so Hardware &
    /// Safety doesn't list the High Power rules among what it simulates: Settings says they stay off.
    @Test func theSimulatorDoesntListTheHighPowerRulesAsSimulated() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .simulationOnly, persist: false, hooks: mac.hooks)
        #expect(model.simulation && !model.canSwitchEnergyMode)
        let row = model.feature(.highPowerRules)
        #expect(row?.state == .unsupported && row?.label == "Not in the simulator", "\(String(describing: row))")
        let groups = FeatureGrouping.groups(model.features, simulated: model.isPureSimulation)
        #expect(groups.first { $0.title == "Simulated" }?.rows.contains { $0.name == FeatureID.highPowerRules.rawValue } == false)
        #expect(groups.flatMap(\.rows).contains { $0.name == FeatureID.highPowerRules.rawValue }, "still listed")
    }

    @Test func withThePolicyOffNothingIsSent() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.cablePluggedIn = false
        mac.temperatureC = 31
        let model = start(mac)
        model.energyModeRules.enabled = true
        mac.run(10, model: model)
        mac.cablePluggedIn = true
        mac.adapterWatts = 140
        mac.run(10, model: model)
        await drainMain()
        #expect(!model.canSwitchEnergyMode && mac.energyModeCalls.isEmpty && !mac.sent.contains(.setEnergyMode))
        model.setEnergyMode(.high, source: .charger)
        #expect(model.lastActionMessage == "Energy Mode wasn't changed: waiting for the Energy Mode check on this Mac.")
    }

    /// Both rule sets on: the charger's Energy Mode belongs to the High Power rules; the Low Power
    /// rules still act on battery.
    @Test func theHighPowerRulesOwnTheChargerWhenBothAreOn() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        mac.cablePluggedIn = false
        mac.temperatureC = 31
        mac.level.percent = 50
        mac.lowPower[.charger] = true
        let model = start(mac)
        var lp = LowPowerRules(); lp.enabled = true; lp.onCharger = .turnOff; lp.onBattery = .turnOn
        model.lowPowerRules = lp
        model.energyModeRules.enabled = true
        mac.run(10, model: model)
        mac.cablePluggedIn = true
        mac.adapterWatts = 140
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.energyModeCalls == [EnergyModeChange(.high, .charger)])
        #expect(!mac.pmsetCalls.contains { $0.source == .charger }, "no lowpowermode for the charger on the same plug-in")
        mac.cablePluggedIn = false
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.pmsetCalls.last == LowPowerChange(true, .battery), "the battery rule still acts")
        // With the High Power rules off, the Low Power rules have the charger again. Low Power Mode is
        // Energy Mode's Low Power, so turning it off sets the charger to Automatic.
        model.energyModeRules.enabled = false
        mac.run(10, model: model)
        await drainMain()
        mac.energyMode[.charger] = .low               // chosen in System Settings meanwhile
        mac.cablePluggedIn = true
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.pmsetCalls.last == LowPowerChange(false, .charger))
        #expect(mac.energyMode[.charger] == .automatic)
    }

    /// Low Power Mode is Energy Mode's Low Power (`powermode 1`): it goes through the checked Energy
    /// Mode path, and turning it off never touches a source that isn't in Low Power (High Power stays).
    @Test func lowPowerModeGoesThroughEnergyMode() async {
        let mac = FakeMac(policy: WritePolicy(powerMode: true))
        let model = start(mac)
        mac.run(10, model: model)
        #expect(model.canSwitchLowPowerMode)
        #expect(mac.energyMode[.charger] == .high)
        model.setLowPowerMode(false)
        await drainMain()
        #expect(mac.energyModeCalls.isEmpty, "already off: High Power on the charger is left alone")
        model.setLowPowerMode(true)
        await drainMain()
        #expect(mac.energyModeCalls == [EnergyModeChange(.low, .charger)])
        #expect(mac.sent.contains(.setEnergyMode))
        model.setLowPowerMode(false)
        await drainMain()
        #expect(mac.energyModeCalls.last == EnergyModeChange(.automatic, .charger))
    }

    /// Without the Energy Mode check passed, Low Power Mode can't be switched and nothing is sent.
    @Test func lowPowerModeWaitsForTheEnergyModeCheck() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        let model = start(mac)
        mac.run(10, model: model)
        #expect(!model.canSwitchLowPowerMode)
        model.setLowPowerMode(true)
        await drainMain()
        #expect(mac.energyModeCalls.isEmpty)
        #expect(model.lastActionMessage == "Low Power Mode wasn't changed: waiting for the Energy Mode check on this Mac.")
    }

    @Test func savedOnlyWhenChangedAndOldStateStillLoads() throws {
        let store = MemoryStateStore()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-energy-state-\(UUID().uuidString)")
        let storage = AppModel.Storage(defaults: store, historyDirectory: dir)
        // State saved before the rules existed (the frozen saved-state golden) loads, with the defaults.
        store.set(Data(try #require(EncodingGoldenTests.savedStateGolden).utf8), forKey: "plateau.state")
        let mac = FakeMac()   // the models' hooks hold it unowned
        defer { withExtendedLifetime(mac) {} }
        let old = AppModel(launchMode: .normal, persist: true, hooks: mac.hooks, storage: storage)
        #expect(old.energyModeRules == EnergyModeRules() && old.tasks.count == 1)
        old.save()
        #expect(!String(decoding: try #require(store.data(forKey: "plateau.state")), as: UTF8.self).contains("energyModeRules"),
                "at the defaults nothing new is written")
        var r = EnergyModeRules(); r.enabled = true; r.minimumChargerWatts = 140; r.maxBatteryTemperatureC = 38
        old.energyModeRules = r
        let reloaded = AppModel(launchMode: .normal, persist: true, hooks: mac.hooks, storage: storage)
        #expect(reloaded.energyModeRules == r)
        // An unreadable value falls back to the defaults without losing the rest.
        let saved = try #require(store.data(forKey: "plateau.state"))
        var raw = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        raw["energyModeRules"] = "garbage"
        store.set(try JSONSerialization.data(withJSONObject: raw), forKey: "plateau.state")
        let damaged = AppModel(launchMode: .normal, persist: true, hooks: mac.hooks, storage: storage)
        #expect(damaged.energyModeRules == EnergyModeRules() && damaged.tasks.count == 1)
    }
}
