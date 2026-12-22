import Foundation
import Testing

@Suite("Setup vocabulary")
struct SetupCheckTests {
    let here = "Mac16,7 macOS 26C62"

    func record(_ result: CheckResultKind, stamp: String, version: Int = 1) -> CheckRecord {
        CheckRecord(feature: .adapterControl, result: result, detail: nil, stamp: stamp, checkVersion: version,
                    helperSource: "abc", finishedAt: Date(timeIntervalSince1970: 1_800_000_000), lines: [],
                    switchedOffByYou: false)
    }

    @Test func consentDropsUnknownNames() throws {
        let data = Data(#"{"features":["adapterControl","lowPowerMode","bogus"]}"#.utf8)
        #expect(try JSONDecoder().decode(SetupConsent.self, from: data).features == [.adapterControl])
    }

    @Test func recordCountsOnlyOnThisMacAndCheckVersion() {
        #expect(record(.passed, stamp: here).stillCounts(stamp: here))
        #expect(!record(.passed, stamp: here).stillCounts(stamp: "Mac16,7 macOS 27A1"))
        #expect(!record(.passed, stamp: here, version: 0).stillCounts(stamp: here))
        #expect(!record(.failed, stamp: here).stillCounts(stamp: here))
    }

    @Test func protocolIsFour() throws {
        #expect(HelperIPC.protocolVersion == 4)
        let req = HelperRequest(command: .runCheck, setupFeature: .adapterControl)
        let back = try JSONDecoder().decode(HelperRequest.self, from: JSONEncoder().encode(req))
        #expect(back == req)
        #expect(back.setupFeature == .adapterControl)
    }

    @Test func olderRequestShapeStillDecodes() throws {
        let data = Data(#"{"protocolVersion":4,"command":"status"}"#.utf8)
        let req = try JSONDecoder().decode(HelperRequest.self, from: data)
        #expect(req.command == .status)
        #expect(req.setupFeature == nil)
        #expect(req.ledLooked == nil)
    }

    @Test func consentOrderIsTheSpecs() {
        #expect(SetupFeature.allCases == [.powerMetrics, .powerMode, .adapterControl, .macOSChargeLimit, .magsafeLED])
        #expect(SetupFeature.allCases.allSatisfy { $0.checkVersion == 1 })
        #expect(SetupFeature.noLimitFormApproved == false)
    }

    @Test func statusRoundTrips() throws {
        let status = SetupStatus(running: RunningCheck(feature: .powerMode, startedAt: Date(timeIntervalSince1970: 1_800_000_000), lines: ["a"]),
                                 features: [SetupFeatureState(feature: .adapterControl, consented: true, record: record(.passed, stamp: here))])
        var resp = HelperResponse(ok: true)
        resp.setup = status
        let back = try JSONDecoder().decode(HelperResponse.self, from: JSONEncoder().encode(resp))
        #expect(back.setup == status)
    }
}
