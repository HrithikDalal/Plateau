import Foundation
import Testing

/// The MagSafe light was removed (2026-12-22: on Mac16,7 the light didn't take the colours written to
/// it). Files and messages written by a Plateau from before still load, and never block anything else.
@Suite("MagSafe light removed: older files and messages")
struct LightRemovalTests {
    let stamp = "Mac16,7 macOS 26C62"
    let folder: String

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-light-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    // 1. The protocol: AppliedState lost `led` and `confirmLED` went, so the version moved on.
    @Test func theProtocolIsVersionFive() {
        #expect(HelperIPC.protocolVersion >= 5)
        #expect(HelperRequest.Command(rawValue: "confirmLED") == nil)
    }

    @Test func aVersionFourRequestIsAnotherVersionNotAFailure() {
        let apply = #"{"protocolVersion":4,"command":"apply","state":{"allowCharging":true,"adapterEnabled":true,"led":"orange","holdOnDisconnect":false}}"#
        #expect(IncomingRequest.decode(Data(apply.utf8)) == .otherVersion(app: 4))
        let confirm = #"{"protocolVersion":4,"command":"confirmLED","ledLooked":true}"#
        #expect(IncomingRequest.decode(Data(confirm.utf8)) == .otherVersion(app: 4))
        let reset = #"{"protocolVersion":4,"command":"reset"}"#
        #expect(IncomingRequest.decode(Data(reset.utf8)) == .resetFromOtherVersion(app: 4))
    }

    /// The other direction: this app and a version 4 helper still installed, whose reply names the light
    /// (`applied.led`, `policy.magsafeLED`, a `magsafeLED` setup row). Another version, not a broken reply.
    @Test func aVersionFourReplyIsAnotherVersionNotAFailure() {
        let reply = #"""
        {"protocolVersion":4,"ok":true,"helperBuild":"6b1bbd32674a",
         "applied":{"allowCharging":true,"adapterEnabled":true,"led":"system","holdOnDisconnect":false},
         "policy":{"adapterControl":true,"chargeInhibit":false,"magsafeLED":false,"lowPowerMode":false,"macOSChargeLimit":true,
                   "evidence":{},"verifiedOn":{"adapterControl":"Mac16,7 macOS 26C62"}},
         "setup":{"features":[{"feature":"magsafeLED","consented":true,
                               "record":{"checkVersion":1,"feature":"magsafeLED","finishedAt":"2026-12-22T11:10:06Z",
                                         "helperSource":"6b1bbd32674a","lines":[],"result":"failed","stamp":"Mac16,7 macOS 26C62",
                                         "switchedOffByYou":false}}]}}
        """#
        #expect(throws: HelperClient.ClientError.incompatible(4)) {
            try HelperClient.decodeReply(Data(reply.utf8), wrote: true)
        }
    }

    @Test func aStateThatStillNamesALightDecodes() throws {
        let json = #"{"allowCharging":false,"adapterEnabled":true,"led":"green","holdOnDisconnect":true}"#
        let s = try JSONDecoder().decode(AppliedState.self, from: Data(json.utf8))
        #expect(!s.allowCharging && s.adapterEnabled && s.holdOnDisconnect)
    }

    // 2. The consent written at install named the light.
    @Test func aConsentThatNamesTheLightStillLoads() throws {
        let json = #"{"features":["powerMetrics","powerMode","adapterControl","macOSChargeLimit","magsafeLED"]}"#
        let c = try JSONDecoder().decode(SetupConsent.self, from: Data(json.utf8))
        #expect(c.features == [.powerMetrics, .powerMode, .adapterControl, .macOSChargeLimit])
        #expect(SetupFeature(rawValue: "magsafeLED") == nil)
    }

    // 3. The rollback record: the light's byte and its "led" entry are dropped, never "unreadable",
    //    and an old "led" entry never counts as an outstanding change (it would block --reset).
    @Test func aRecordThatNamesTheLightLoadsWithoutIt() throws {
        let path = folder + "/helper-state.json"
        let json = #"{"schema":1,"dirty":["led","adapter"],"ledOriginal":3,"assumed":["led"]}"#
        try Data(json.utf8).write(to: URL(fileURLWithPath: path))
        let l = HelperStateStore(path: path, requireRootOwner: false).read()
        #expect(!l.unreadable && l.trusted)
        #expect(l.state.dirty == ["adapter"], "the charger stays outstanding")
        #expect(l.state.assumed.isEmpty)
    }

    @Test func thisMacsRecordWithOnlyTheLightsByteHasNothingOutstanding() throws {
        let path = folder + "/helper-state.json"
        try Data(#"{"schema":1,"dirty":["led"],"ledOriginal":3}"#.utf8).write(to: URL(fileURLWithPath: path))
        let l = HelperStateStore(path: path, requireRootOwner: false).read()
        #expect(!l.unreadable && l.state.dirty.isEmpty)
        #expect(HelperExit.reset(outstanding: l.state.dirty.sorted()) == 0)
        #expect(HelperExit.reset(outstanding: ["led"]) == 1, "a name this helper doesn't know still blocks")
    }

    // 4. The policy file the helper wrote kept a key for the light.
    @Test func aPolicyThatNamesTheLightStillLoadsEverythingElse() {
        let json = #"""
        {"adapterControl":true,"chargeInhibit":false,"magsafeLED":true,"lowPowerMode":false,"macOSChargeLimit":true,
         "powerMetrics":true,"powerMode":true,
         "evidence":{"magsafeLED":"green, orange and off","adapterControl":"charger off and on"},
         "verifiedOn":{"adapterControl":"Mac16,7 macOS 26C62","macOSChargeLimit":"Mac16,7 macOS 26C62",
                       "powerMetrics":"Mac16,7 macOS 26C62","powerMode":"Mac16,7 macOS 26C62","magsafeLED":"Mac16,7 macOS 26C62"}}
        """#
        let (p, note) = WritePolicy.load(data: Data(json.utf8), ownerUID: 0, mode: 0o644,
                                         identity: MachineIdentity(model: "Mac16,7", osBuild: "26C62"))
        #expect(p.adapterControl && p.macOSChargeLimit && p.powerMetrics && !p.chargeInhibit)
        // Energy Mode's check has changed since this file's pass (it is at version 2), so that one waits.
        #expect(!p.powerMode)
        #expect(note == "Policy loaded. Its check has changed since it passed, so disabled until the new check passes: powerMode.")
        #expect(!WritePolicy.mechanismNames.contains("magsafeLED"))
    }

    // 5. Saved app settings.
    @Test func savedSettingsThatNameTheLightStillLoad() throws {
        let json = #"{"chargeLimit":85,"magsafeIndicatesLimit":true,"heatProtectionEnabled":true,"maxTemperatureC":38}"#
        let s = try JSONDecoder().decode(ChargeSettings.self, from: Data(json.utf8))
        #expect(s.chargeLimit == 85 && s.heatProtectionEnabled && s.maxTemperatureC == 38)
    }

    // 6. The light check's last result is still on disk.
    @Test func aLeftoverLightResultIsIgnored() throws {
        let checks = folder + "/checks"
        try FileManager.default.createDirectory(atPath: checks, withIntermediateDirectories: true)
        let record = #"{"checkVersion":1,"feature":"magsafeLED","finishedAt":"2026-12-22T11:10:06Z","helperSource":"6b1bbd32674a","lines":[],"result":"failed","stamp":"Mac16,7 macOS 26C62","switchedOffByYou":false}"#
        try Data(record.utf8).write(to: URL(fileURLWithPath: checks + "/magsafeLED.json"))
        try Data(#"{"features":["powerMetrics","magsafeLED"]}"#.utf8).write(to: URL(fileURLWithPath: folder + "/setup-consent.json"))
        let status = SetupStore(folder: folder, requireRoot: false).status(running: nil)
        #expect(status.features.map(\.feature) == [.powerMetrics, .powerMode, .adapterControl, .macOSChargeLimit])
        #expect(status.features.first { $0.feature == .powerMetrics }?.consented == true)
    }
}
