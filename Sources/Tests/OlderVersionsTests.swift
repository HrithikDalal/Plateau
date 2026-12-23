import Foundation
import Testing

/// Protocol 6 (2026-12-22): Low Power Mode goes through Energy Mode (`powermode 1`), so the separate
/// `setLowPowerMode` command and the policy's `lowPowerMode` switch went. Files and messages written by
/// a Plateau from before still load, and never block anything else.
@Suite("Older files and messages: protocol 5 and before")
struct OlderVersionsTests {
    @Test func theSeparateLowPowerCommandIsGone() {
        #expect(HelperIPC.protocolVersion >= 6)
        #expect(HelperRequest.Command(rawValue: "setLowPowerMode") == nil)
        #expect(!WritePolicy.mechanismNames.contains("lowPowerMode"))
    }

    @Test func aVersionFiveRequestIsAnotherVersionNotAFailure() {
        let low = #"{"protocolVersion":5,"command":"setLowPowerMode","lowPowerMode":true,"lowPowerModeSource":"battery"}"#
        #expect(IncomingRequest.decode(Data(low.utf8)) == .otherVersion(app: 5))
        let apply = #"{"protocolVersion":5,"command":"apply","state":{"allowCharging":true,"adapterEnabled":false,"holdOnDisconnect":false}}"#
        #expect(IncomingRequest.decode(Data(apply.utf8)) == .otherVersion(app: 5))
        // A reset from any version is still carried out: an old app can always switch the charger back on.
        let reset = #"{"protocolVersion":5,"command":"reset"}"#
        #expect(IncomingRequest.decode(Data(reset.utf8)) == .resetFromOtherVersion(app: 5))
    }

    @Test func aVersionFiveReplyIsAnotherVersionNotAFailure() {
        let reply = #"""
        {"protocolVersion":5,"ok":true,"helperBuild":"2b45a500aaaa",
         "applied":{"allowCharging":true,"adapterEnabled":true,"holdOnDisconnect":false},
         "policy":{"adapterControl":true,"chargeInhibit":false,"lowPowerMode":false,"macOSChargeLimit":true,
                   "evidence":{},"verifiedOn":{"adapterControl":"Mac16,7 macOS 26C62"}}}
        """#
        #expect(throws: HelperClient.ClientError.incompatible(5)) {
            try HelperClient.decodeReply(Data(reply.utf8), wrote: true)
        }
    }

    /// Plateau 0.2.0 (protocol 6) doesn't say what macOS's preferences hold, and would write a limit without
    /// checking what it replaces. Its helper is another version: Plateau asks for the update first.
    @Test func theHelperOf020IsAnotherVersion() {
        let reply = #"{"protocolVersion":6,"ok":true,"helperBuild":"bb5deab15e3c","applied":{"adapterEnabled":true},"policy":{"adapterControl":true,"macOSChargeLimit":true,"evidence":{},"verifiedOn":{}}}"#
        #expect(throws: HelperClient.ClientError.incompatible(6)) { try HelperClient.decodeReply(Data(reply.utf8), wrote: true) }
        let set = #"{"protocolVersion":6,"command":"setMacOSLimit","macOSLimit":80,"onlyIfUnchanged":true}"#
        #expect(IncomingRequest.decode(Data(set.utf8)) == .otherVersion(app: 6))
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
