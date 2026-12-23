import Foundation
import Testing

/// The exact bytes of what Plateau saves and what it sends to the helper, frozen before any refactor
/// (architect 12 and 13). The installed helper and the user's saved settings read these: a renamed key or
/// raw value would fail silently there, so it must fail loudly here. Change a golden only together with a
/// protocol bump (wire) or a migration (saved state), never to make a refactor pass.
@Suite("Encodings frozen: saved state and helper messages")
@MainActor
struct EncodingGoldenTests {
    /// Sorted keys, no whitespace: the same value always gives the same text.
    static func canon<T: Encodable>(_ value: T) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try! e.encode(value), as: UTF8.self)
    }
    static func canon(json data: Data) -> String {
        let obj = try! JSONSerialization.jsonObject(with: data)
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    static let t0 = Date(timeIntervalSinceReferenceDate: 788_000_000)
    static let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    static var cases: [(String, String)] {
        let sample = BatterySnapshot(timestamp: t0, percent: 80, isPluggedIn: true, isCharging: false)
        var history = BatteryHistory()
        _ = history.record(sample)
        return [
            ("ChargeSettings", canon(ChargeSettings())),
            ("ChargeController", canon(ChargeController())),
            ("ScheduledTask", canon(ScheduledTask(id: id, action: .setChargeLimit(80), start: t0, rule: .weekly([2])))),
            // Its own id is random at creation; everything else is frozen.
            ("ScheduleLogEntry", canon(ScheduleLogEntry(taskID: id, action: .topUp, occurrence: t0, ranAt: t0, outcome: "Done"))
                .replacingOccurrences(of: #""id":"[0-9A-F-]{36}""#, with: #""id":"<random>""#, options: .regularExpression)),
            ("PopoverLayout", canon(PopoverLayout())),
            ("LowPowerRules", canon(LowPowerRules())),
            ("NotificationSettings", canon(NotificationSettings())),
            ("NotificationPlanner", canon(NotificationPlanner())),
            ("MenuBarStyle", canon(MenuBarStyle.allCases)),
            ("BatteryHistory", canon(history)),
            ("WritePolicy", canon(WritePolicy(adapterControl: true, evidence: ["adapterControl": "checked"], verifiedOn: ["adapterControl": "Mac16,7"]))),
            ("AppliedState", canon(AppliedState(allowCharging: false, adapterEnabled: true, holdOnDisconnect: true))),
            ("HelperRequest.apply", canon(HelperRequest(command: .apply, state: AppliedState()))),
            ("HelperRequest.macOSLimit", canon(HelperRequest(command: .setMacOSLimit, macOSLimit: 85, onlyIfUnchanged: true))),
            ("HelperResponse", canon(HelperResponse(ok: true, applied: AppliedState(), policy: WritePolicy(), policyNote: "off",
                                                    refused: ["adapterControl"], macOSLimitChanged: false, helperBuild: "abc"))),
            ("HelperRequest.powerSample", canon(HelperRequest(command: .powerSample))),
            ("HelperResponse.powerSample", canon(HelperResponse(ok: true, helperBuild: nil,
                                                                powerSample: PowerSample(cpuMilliwatts: 1234.5, gpuMilliwatts: 56, aneMilliwatts: 0, ageSeconds: 2.5)))),
            ("HelperRequest.energyMode", canon(HelperRequest(command: .setEnergyMode, energyMode: .high, energyModeSource: .charger))),
            ("EnergyModeRules", canon(EnergyModeRules())),
            ("WritePolicy.powerMode", canon(WritePolicy(powerMode: true, verifiedOn: ["powerMode": "Mac16,7 macOS 26C62"]))),
            ("WritePolicy.powerMetrics", canon(WritePolicy(powerMetrics: true, verifiedOn: ["powerMetrics": "Mac16,7 macOS 26C62"]))),
            ("WritePolicy.checkVersions", canon(WritePolicy(powerMode: true, verifiedOn: ["powerMode": "Mac16,7 macOS 26C62"],
                                                            checkVersions: ["powerMode": 2]))),
            ("HelperRequest.stopCheckAtQuit", canon(HelperRequest(command: .stopCheck, appQuitting: true))),
        ]
    }

    static let goldens: [String: String] = [
        "ChargeSettings": #"{"automaticDischarge":false,"calibrationLowPercent":10,"chargeLimit":80,"heatProtectionEnabled":false,"keepLimitWhenAppClosed":false,"maxTemperatureC":35,"preventSleepUntilLimit":false,"sailingEnabled":false,"sailingRange":5,"stopChargingWhenSleeping":false}"#,
        "ChargeController": #"{"heat":{"phase":{"idle":{}},"window":300},"sailingLatched":false,"sleepPending":false,"topUpActive":false}"#,
        "ScheduledTask": #"{"action":{"setChargeLimit":{"_0":80}},"enabled":true,"id":"11111111-2222-3333-4444-555555555555","rule":{"weekly":{"_0":[2]}},"start":788000000}"#,
        "ScheduleLogEntry": #"{"action":{"topUp":{}},"id":"<random>","occurrence":788000000,"outcome":"Done","ranAt":788000000,"taskID":"11111111-2222-3333-4444-555555555555"}"#,
        "PopoverLayout": #"[{"section":"limit","visible":true},{"section":"actions","visible":true},{"section":"keepAwake","visible":true},{"section":"powerFlow","visible":true},{"section":"stats","visible":true},{"section":"history","visible":false}]"#,
        "LowPowerRules": #"{"enabled":false,"lowPercent":20,"onBattery":"leave","onCharger":"turnOff"}"#,
        "NotificationSettings": #"{"notifyInSimulation":false,"overrides":{}}"#,
        "NotificationPlanner": #"{"lastPosted":{}}"#,
        "MenuBarStyle": #"["iconAndPercent","percentOnly","iconOnly","iconAndTime","iconAndPower"]"#,
        "BatteryHistory": #"{"interval":60,"retention":604800,"samples":[{"batteryPowerW":0,"percent":80,"pluggedIn":true,"timestamp":788000000}]}"#,
        "WritePolicy": #"{"adapterControl":true,"chargeInhibit":false,"evidence":{"adapterControl":"checked"},"macOSChargeLimit":false,"verifiedOn":{"adapterControl":"Mac16,7"}}"#,
        "AppliedState": #"{"adapterEnabled":true,"allowCharging":false,"holdOnDisconnect":true}"#,
        "HelperRequest.apply": #"{"command":"apply","protocolVersion":6,"state":{"adapterEnabled":true,"allowCharging":true,"holdOnDisconnect":false}}"#,
        "HelperRequest.macOSLimit": #"{"command":"setMacOSLimit","macOSLimit":85,"onlyIfUnchanged":true,"protocolVersion":6}"#,
        "HelperResponse": #"{"applied":{"adapterEnabled":true,"allowCharging":true,"holdOnDisconnect":false},"helperBuild":"abc","macOSLimitChanged":false,"ok":true,"policy":{"adapterControl":false,"chargeInhibit":false,"evidence":{},"macOSChargeLimit":false,"verifiedOn":{}},"policyNote":"off","protocolVersion":6,"refused":["adapterControl"]}"#,
        // Protocol 3, new: the power sample request, and a reply carrying one; a policy with the new switch on.
        "HelperRequest.powerSample": #"{"command":"powerSample","protocolVersion":6}"#,
        "HelperResponse.powerSample": #"{"ok":true,"powerSample":{"ageSeconds":2.5,"aneMilliwatts":0,"cpuMilliwatts":1234.5,"gpuMilliwatts":56},"protocolVersion":6}"#,
        "HelperRequest.energyMode": #"{"command":"setEnergyMode","energyMode":2,"energyModeSource":"charger","protocolVersion":6}"#,
        // Saved only once changed from these defaults (AppModel.Stored.energyModeRules, optional).
        "EnergyModeRules": #"{"enabled":false,"maxBatteryTemperatureC":40,"minimumChargerWatts":90}"#,
        "WritePolicy.powerMode": #"{"adapterControl":false,"chargeInhibit":false,"evidence":{},"macOSChargeLimit":false,"powerMode":true,"verifiedOn":{"powerMode":"Mac16,7 macOS 26C62"}}"#,
        "WritePolicy.powerMetrics": #"{"adapterControl":false,"chargeInhibit":false,"evidence":{},"macOSChargeLimit":false,"powerMetrics":true,"verifiedOn":{"powerMetrics":"Mac16,7 macOS 26C62"}}"#,
        // The version of the check that passed, written only for switches a check turned on.
        "WritePolicy.checkVersions": #"{"adapterControl":false,"chargeInhibit":false,"checkVersions":{"powerMode":2},"evidence":{},"macOSChargeLimit":false,"powerMode":true,"verifiedOn":{"powerMode":"Mac16,7 macOS 26C62"}}"#,
        // The stop Plateau sends as it quits (optional, same protocol: a helper without the field takes it
        // as the person's Stop, and the person's Stop is sent without it).
        "HelperRequest.stopCheckAtQuit": #"{"appQuitting":true,"command":"stopCheck","protocolVersion":6}"#,
    ]

    @Test func eachTypeEncodesExactlyAsFrozen() {
        for (name, actual) in Self.cases {
            guard let golden = Self.goldens[name] else {
                print("GOLDEN \(name)\t\(actual)")
                Issue.record("no golden for \(name)")
                continue
            }
            #expect(actual == golden, "\(name) changed shape")
        }
    }

    /// The whole saved blob, through the model's real save.
    @Test func theSavedStateEncodesExactlyAsFrozen() throws {
        let store = MemoryStateStore()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("golden-\(UUID().uuidString)")
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: true, hooks: mac.hooks,
                             storage: AppModel.Storage(defaults: store, historyDirectory: dir))
        model.tasks = [ScheduledTask(id: Self.id, action: .topUp, start: Self.t0, rule: .daily)]
        model.save()
        let data = try #require(store.data(forKey: "plateau.state"))
        let actual = Self.canon(json: data)
        guard let golden = Self.savedStateGolden else {
            print("GOLDEN Stored\t\(actual)")
            Issue.record("no golden for the saved state")
            return
        }
        #expect(actual == golden)
    }

    static let savedStateGolden: String? = #"{"catchUpMissed":false,"controller":{"heat":{"phase":{"idle":{}},"window":300},"sailingLatched":false,"sleepPending":false,"topUpActive":false},"lowPowerRules":{"enabled":false,"lowPercent":20,"onBattery":"leave","onCharger":"turnOff"},"menuBarStyle":"iconAndPercent","notificationPlanner":{"lastPosted":{}},"notificationSettings":{"notifyInSimulation":false,"overrides":{}},"popoverLayout":[{"section":"limit","visible":true},{"section":"actions","visible":true},{"section":"keepAwake","visible":true},{"section":"powerFlow","visible":true},{"section":"stats","visible":true},{"section":"history","visible":false}],"schema":1,"settings":{"automaticDischarge":false,"calibrationLowPercent":10,"chargeLimit":80,"heatProtectionEnabled":false,"keepLimitWhenAppClosed":false,"maxTemperatureC":35,"preventSleepUntilLimit":false,"sailingEnabled":false,"sailingRange":5,"stopChargingWhenSleeping":false},"showPercentInMenuBar":true,"simSpeed":60,"simulation":false,"taskLog":[],"tasks":[{"action":{"topUp":{}},"enabled":true,"id":"11111111-2222-3333-4444-555555555555","rule":{"daily":{}},"start":788000000}],"updateInterval":5}"#
}
