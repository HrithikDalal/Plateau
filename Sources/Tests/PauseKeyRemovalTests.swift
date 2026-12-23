import Foundation
import Testing

/// Architect 1 (2026-12-23): the pause key (charge inhibit: CHTE, CH0B+CH0C) and CH0I went, with every
/// feature that needed them (Sailing, Stop charging when sleeping, Keep the limit after quitting, Stay
/// awake until the limit). Files written by a Plateau from before still load: the removed keys are
/// ignored and everything else keeps its meaning. The fixtures below are in the format the code wrote
/// before the removal (EncodingGoldenTests and RollbackRecordGoldenTests at b66e8e4), with the removed
/// switches on.
@Suite("Older files: from before the pause key went")
struct PauseKeyRemovalTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-a1-\(UUID().uuidString)").path

    /// `ChargeSettings` as saved before, with every removed switch on.
    static let oldSettings = #"{"automaticDischarge":true,"calibrationLowPercent":15,"chargeLimit":75,"heatProtectionEnabled":true,"keepLimitWhenAppClosed":true,"maxTemperatureC":38,"preventSleepUntilLimit":true,"sailingEnabled":true,"sailingRange":7,"stopChargingWhenSleeping":true}"#

    @Test func oldSettingsWithTheRemovedSwitchesStillLoad() throws {
        let s = try JSONDecoder().decode(ChargeSettings.self, from: Data(Self.oldSettings.utf8))
        #expect(s.chargeLimit == 75 && s.automaticDischarge && s.heatProtectionEnabled)
        #expect(s.maxTemperatureC == 38 && s.calibrationLowPercent == 15)
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any] ?? [:]
        for gone in ["sailingEnabled", "sailingRange", "stopChargingWhenSleeping", "keepLimitWhenAppClosed", "preventSleepUntilLimit"] {
            #expect(written[gone] == nil, "\(gone) isn't written back")
        }
    }

    /// The app's whole saved state as written before: EncodingGoldenTests' saved-state golden at b66e8e4,
    /// with the removed switches and the sailing latch on, a 75% limit and heat protection on.
    static let oldSavedState = #"{"catchUpMissed":false,"controller":{"heat":{"phase":{"idle":{}},"window":300},"sailingLatched":true,"sleepPending":false,"topUpActive":false},"lowPowerRules":{"enabled":false,"lowPercent":20,"onBattery":"leave","onCharger":"turnOff"},"menuBarStyle":"iconAndPercent","notificationPlanner":{"lastPosted":{}},"notificationSettings":{"notifyInSimulation":false,"overrides":{}},"popoverLayout":[{"section":"limit","visible":true},{"section":"actions","visible":true},{"section":"keepAwake","visible":true},{"section":"powerFlow","visible":true},{"section":"stats","visible":true},{"section":"history","visible":false}],"schema":1,"settings":{"automaticDischarge":false,"calibrationLowPercent":10,"chargeLimit":75,"heatProtectionEnabled":true,"keepLimitWhenAppClosed":true,"maxTemperatureC":35,"preventSleepUntilLimit":true,"sailingEnabled":true,"sailingRange":5,"stopChargingWhenSleeping":true},"showPercentInMenuBar":true,"simSpeed":60,"simulation":false,"taskLog":[],"tasks":[{"action":{"topUp":{}},"enabled":true,"id":"11111111-2222-3333-4444-555555555555","rule":{"daily":{}},"start":788000000}],"updateInterval":5}"#

    @Test @MainActor func anOldSavedStateLoadsAndTheNextSaveDropsTheRemovedSwitches() throws {
        let store = MemoryStateStore()
        let storage = AppModel.Storage(defaults: store, historyDirectory: URL(fileURLWithPath: dir + "/history"))
        store.set(Data(Self.oldSavedState.utf8), forKey: "plateau.state")
        let mac = FakeMac()   // the model's hooks hold it unowned
        defer { withExtendedLifetime(mac) {} }
        let model = AppModel(launchMode: .normal, persist: true, hooks: mac.hooks, storage: storage)
        #expect(model.settings.chargeLimit == 75 && model.settings.heatProtectionEnabled, "nothing else is lost")
        #expect(model.tasks.count == 1)
        model.save()
        let saved = String(decoding: try #require(store.data(forKey: "plateau.state")), as: UTF8.self)
        for gone in ["sailingLatched", "sailingEnabled", "sailingRange", "stopChargingWhenSleeping", "keepLimitWhenAppClosed",
                     "preventSleepUntilLimit"] {
            #expect(!saved.contains(gone), "\(gone) isn't written back")
        }
    }

    /// A rollback record that lists the pause key (written by an older helper) loads, the pause key no
    /// longer counts as outstanding, and the next save drops it.
    @Test func aRecordListingThePauseKeyLoadsAndIsCleared() throws {
        let store = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data(#"{"schema":1,"dirty":["inhibit"],"assumed":["inhibit"]}"#.utf8).write(to: URL(fileURLWithPath: store.path))
        let loaded = store.read()
        #expect(!loaded.unreadable)
        #expect(loaded.state.dirty.isEmpty && loaded.state.assumed.isEmpty)
        let ctl = SMCController(smc: FakeSMC.thisMac(), probe: HardwareProber.probe(smc: FakeSMC.thisMac()), policy: .disabled,
                                policyNote: "", store: store, batteryPercent: { 80 })
        #expect(!ctl.hasOutstandingChanges && ctl.chargingAtDefaults)
        ctl.rollBack(why: "startup")
        try store.update { _ in }
        let onDisk = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: store.path))) as? [String: Any]
        #expect((onDisk?["dirty"] as? [String]) == [], "the next save drops it")
        #expect(HelperExit.reset(outstanding: ctl.outstandingChanges) == 0)
    }

    /// With the charger listed too, the charger is still switched back on and the record ends empty.
    @Test func aRecordListingThePauseKeyAndTheChargerStillRestoresTheCharger() throws {
        let store = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data(#"{"schema":1,"dirty":["adapter","inhibit"]}"#.utf8).write(to: URL(fileURLWithPath: store.path))
        let smc = FakeSMC.thisMac()
        smc.keys["CHIE"]!.bytes = [0x08]
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: .disabled,
                                policyNote: "", store: store, batteryPercent: { 80 })
        #expect(ctl.outstandingChanges == ["adapter"])
        #expect(!ctl.current.adapterEnabled)
        ctl.rollBack(why: "startup")
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        #expect(!ctl.hasOutstandingChanges && ctl.current == .safeDefault)
        #expect(!smc.writes.contains { ["CHTE", "CH0B", "CH0C", "CH0I"].contains($0.key) })
    }

    /// The policy this Mac's helper wrote says `"chargeInhibit": false`; a hand-written one may say true.
    /// Either way the key is ignored, everything else keeps its meaning, and it isn't written back.
    @Test func aPolicyThatStillNamesThePauseKeyLoads() throws {
        let json = #"""
        {"adapterControl":true,"chargeInhibit":true,"macOSChargeLimit":true,
         "evidence":{"adapterControl":"checked by Plateau"},
         "verifiedOn":{"adapterControl":"Mac16,7 macOS 26C62","chargeInhibit":"Mac16,7 macOS 26C62","macOSChargeLimit":"Mac16,7 macOS 26C62"}}
        """#
        let id = MachineIdentity(model: "Mac16,7", osBuild: "26C62")
        let (p, note) = WritePolicy.load(data: Data(json.utf8), ownerUID: 0, mode: 0o644, identity: id)
        #expect(p.adapterControl && p.macOSChargeLimit)
        #expect(!note.contains("chargeInhibit"))
        #expect(!WritePolicy.mechanismNames.contains("chargeInhibit"))
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any]
        #expect(written?["chargeInhibit"] == nil, "the switch isn't written back")
    }

    /// A protocol-6 `apply` from a build before the removal (never shipped, but built) still decodes:
    /// the charger half is kept and the removed fields are ignored.
    @Test func aStateThatStillNamesThePauseDecodes() throws {
        let apply = #"{"command":"apply","protocolVersion":6,"state":{"adapterEnabled":false,"allowCharging":false,"holdOnDisconnect":true}}"#
        guard case .request(let r) = IncomingRequest.decode(Data(apply.utf8)) else { Issue.record("not decoded"); return }
        #expect(r.state == AppliedState(adapterEnabled: false))
    }

    @Test func onlyTheChargerKeyIsProbedOrWritable() {
        #expect(SMCKeys.writable == ["CHIE"])
        for key in ["CHTE", "CH0B", "CH0C", "CH0I"] {
            #expect(!SMCKeys.allProbed.contains(key), "\(key) isn't probed")
            #expect(throws: (any Error).self) { try SMCKeys.checkWritable(key) }
        }
        #expect(Mechanism.retired.contains("inhibit"))
        #expect(HelperState.assumedFromUnreadable.dirty == ["adapter"])
    }
}
