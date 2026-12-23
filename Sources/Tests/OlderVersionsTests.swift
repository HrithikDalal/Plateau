import Foundation
import Testing

/// Files and messages written by an earlier Plateau still load or are recognised as another version, and
/// never block anything else. Since protocol 6, Low Power Mode goes through Energy Mode (`powermode 1`):
/// there is no `setLowPowerMode` command and no `lowPowerMode` policy switch.
@Suite("Older files and messages")
struct OlderVersionsTests {
    @Test func theSeparateLowPowerCommandIsGone() {
        #expect(HelperRequest.Command(rawValue: "setLowPowerMode") == nil)
        #expect(!WritePolicy.mechanismNames.contains("lowPowerMode"))
    }

    @Test(arguments: [
        (4, #"{"protocolVersion":4,"command":"apply","state":{"allowCharging":true,"adapterEnabled":true,"led":"orange","holdOnDisconnect":false}}"#),
        (4, #"{"protocolVersion":4,"command":"confirmLED","ledLooked":true}"#),
        (5, #"{"protocolVersion":5,"command":"setLowPowerMode","lowPowerMode":true,"lowPowerModeSource":"battery"}"#),
        (5, #"{"protocolVersion":5,"command":"apply","state":{"allowCharging":true,"adapterEnabled":false,"holdOnDisconnect":false}}"#),
        (6, #"{"protocolVersion":6,"command":"setMacOSLimit","macOSLimit":80,"onlyIfUnchanged":true}"#),
    ])
    func anOlderAppsRequestIsAnotherVersionNotAFailure(version: Int, request: String) {
        #expect(IncomingRequest.decode(Data(request.utf8)) == .otherVersion(app: version))
    }

    /// A reset from any version is still carried out: an old app can always switch the charger back on.
    @Test(arguments: [4, 5, 6]) func anOlderAppsResetIsCarriedOut(version: Int) {
        let reset = #"{"protocolVersion":\#(version),"command":"reset"}"#
        #expect(IncomingRequest.decode(Data(reset.utf8)) == .resetFromOtherVersion(app: version))
    }

    /// The other direction: this app with an older helper still installed. Another version, never a broken
    /// reply, so Plateau asks for the update. Version 4 names the MagSafe light; version 6 is 0.2.0, which
    /// doesn't say what macOS's preferences hold and would write a limit without checking what it replaces.
    @Test(arguments: [
        (4, #"""
        {"protocolVersion":4,"ok":true,"helperBuild":"6b1bbd32674a",
         "applied":{"allowCharging":true,"adapterEnabled":true,"led":"system","holdOnDisconnect":false},
         "policy":{"adapterControl":true,"chargeInhibit":false,"magsafeLED":false,"lowPowerMode":false,"macOSChargeLimit":true,
                   "evidence":{},"verifiedOn":{"adapterControl":"Mac16,7 macOS 26C62"}},
         "setup":{"features":[{"feature":"magsafeLED","consented":true,
                               "record":{"checkVersion":1,"feature":"magsafeLED","finishedAt":"2026-12-22T11:10:06Z",
                                         "helperSource":"6b1bbd32674a","lines":[],"result":"failed","stamp":"Mac16,7 macOS 26C62",
                                         "switchedOffByYou":false}}]}}
        """#),
        (5, #"""
        {"protocolVersion":5,"ok":true,"helperBuild":"2b45a500aaaa",
         "applied":{"allowCharging":true,"adapterEnabled":true,"holdOnDisconnect":false},
         "policy":{"adapterControl":true,"chargeInhibit":false,"lowPowerMode":false,"macOSChargeLimit":true,
                   "evidence":{},"verifiedOn":{"adapterControl":"Mac16,7 macOS 26C62"}}}
        """#),
        (6, #"""
        {"protocolVersion":6,"ok":true,"helperBuild":"bb5deab15e3c","applied":{"adapterEnabled":true},
         "policy":{"adapterControl":true,"macOSChargeLimit":true,"evidence":{},"verifiedOn":{}}}
        """#),
    ])
    func anOlderHelpersReplyIsAnotherVersionNotAFailure(version: Int, reply: String) {
        #expect(throws: HelperClient.ClientError.incompatible(version)) {
            try HelperClient.decodeReply(Data(reply.utf8), wrote: true)
        }
    }

    /// The policy on this Mac was written with `"lowPowerMode": false`; one written by hand may say true.
    /// Either way the key is ignored and every other switch keeps its meaning.
    @Test func aPolicyThatStillNamesLowPowerModeLoads() throws {
        let json = #"""
        {"adapterControl":true,"chargeInhibit":false,"lowPowerMode":true,"macOSChargeLimit":true,"powerMode":true,
         "evidence":{"adapterControl":"checked by Plateau"},
         "verifiedOn":{"adapterControl":"Mac16,7 macOS 26C62","macOSChargeLimit":"Mac16,7 macOS 26C62","powerMode":"Mac16,7 macOS 26C62","lowPowerMode":"Mac16,7 macOS 26C62"}}
        """#
        let id = MachineIdentity(model: "Mac16,7", osBuild: "26C62")
        let (p, note) = WritePolicy.load(data: Data(json.utf8), ownerUID: 0, mode: 0o644, identity: id)
        #expect(p.adapterControl && p.macOSChargeLimit)
        // Energy Mode's check is at version 2 (it always tries Low Power now), and this file's pass is
        // from version 1: off until the new check passes, which the app asks for by itself.
        #expect(!p.powerMode && note.contains("powerMode"))
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any]
        #expect(written?["lowPowerMode"] == nil, "the switch isn't written back")
        #expect(written?["adapterControl"] as? Bool == true)
    }
}
