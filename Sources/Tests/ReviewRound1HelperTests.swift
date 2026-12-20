import Foundation
import Testing

/// Review round 1: hand-backs that must reach a helper that may still be listening, and the one reset
/// sent to a helper of another version.
@Suite("Round 1: hand-backs during a link error, and a reset across versions")
@MainActor
struct ReviewRound1HelperTests {
    /// A discharge is confirmed, then replies start timing out: the link is in error, not gone.
    func dischargingWithLateReplies() -> (FakeMac, AppModel) {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.startDischarge(to: 60)
        #expect(mac.chargerOff)
        mac.replyDelay = 5
        mac.run(45, model: model)   // past a 30 s heartbeat, whose reply times out
        if case .error = model.helper {} else { Issue.record("expected the link in error, got \(model.helper)") }
        #expect(mac.chargerOff, "well inside the helper's 90 s watchdog")
        return (mac, model)
    }

    /// Engineer r1 minor 2.
    @Test func quittingDuringALinkErrorStillHandsBack() {
        let (mac, model) = dischargingWithLateReplies()
        model.shutdown()
        #expect(!mac.chargerOff, "the hand-back reached the helper; no wait for its watchdog")
    }

    @Test func switchingToTheSimulatorDuringALinkErrorStillHandsBack() {
        let (mac, model) = dischargingWithLateReplies()
        model.simulation = true
        #expect(mac.sent.last == .reset)
        #expect(!mac.chargerOff)
    }

    @Test func nothingIsSentWhenTheHelperIsntInstalled() {
        let mac = FakeMac()
        mac.installed = false
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        let before = mac.sent.count
        model.shutdown()
        #expect(mac.sent.count == before)
    }

    /// Architect r1 minor 3: one reset per mismatch, then status polls (to notice a reinstall).
    @Test func aHelperOfAnotherVersionGetsOneReset() {
        var link = HelperLink()
        let t0 = Date(timeIntervalSince1970: 2_000_000_000)
        link.markIncompatible(HelperIPC.protocolVersion + 1)
        #expect(link.pollRequest(wanted: AppliedState(), now: t0).command == .reset)
        #expect(link.pollRequest(wanted: AppliedState(), now: t0 + 30).command == .status)
        #expect(link.pollRequest(wanted: AppliedState(), now: t0 + 60).command == .status)
        link.absorb(HelperResponse(ok: true), now: t0 + 90)          // reinstalled: matches again
        link.markIncompatible(nil)                                     // and later doesn't
        #expect(link.pollRequest(wanted: AppliedState(), now: t0 + 120).command == .reset)
    }

    /// Architect r2 minor 2: the reset to a helper of another version goes as soon as the mismatch shows.
    @Test func aMismatchedHelperIsResetAtOnce() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.startDischarge(to: 60)
        #expect(mac.chargerOff, "held for the earlier app")
        mac.helperProtocol = HelperIPC.protocolVersion + 1   // reinstalled from another build
        model.refreshHelper(force: true)                     // the next check sees it
        if case .incompatible = model.helper {} else { Issue.record("expected a mismatch, got \(model.helper)") }
        #expect(!mac.chargerOff, "released by the reset, without waiting for a 30 s poll")
        #expect(mac.sent.filter { $0 == .reset }.count == 1, "one reset per mismatch")
        mac.run(120, model: model)
        #expect(mac.sent.filter { $0 == .reset }.count == 1)
    }
}
