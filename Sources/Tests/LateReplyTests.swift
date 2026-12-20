import Foundation
import Testing

/// Architect #11: replies that arrive late, or not at all before the client gives up. The fake helper
/// acts when a request arrives; only the app's view of it is delayed.
@Suite("Late helper replies")
@MainActor
struct LateReplyTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        return model
    }

    @Test func aReplyASecondLateStillLeadsToTheSameEnd() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 90
        mac.replyDelay = 1
        let model = start(mac)
        mac.run(20, model: model)
        #expect(model.startDischarge(to: 80) == nil)
        mac.run(30, model: model)
        #expect(mac.chargerOff, "the helper acted on the request")
        #expect(model.chargerHeldOff, "and the app heard about it, a second late")
        #expect(model.helper == .connected)
        model.stopDischarge()
        mac.run(20, model: model)
        #expect(!mac.chargerOff && !model.chargerHeldOff)
    }

    /// The worst case for the 90 s heartbeat: every reply times out at the client. Found 2026-12-20:
    /// while its link is in error the app only polls status, so neither the discharge's heartbeats nor
    /// the Stop reach the helper; the helper's own 90 s timeout is what switches the charger back on.
    /// Safe, but up to about 105 s late. The fix (retry with the instruction, not a status poll) is in
    /// `HelperLink` (Core, part of the helper's build ID), so it lands on `helper-next`, where this test
    /// expects the charger back within 30 s. Here it pins the fail-safe.
    @Test func repliesThatAlwaysTimeOutNeverStrandTheCharger() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 90
        let model = start(mac)
        mac.run(20, model: model)
        mac.replyDelay = 5
        #expect(model.startDischarge(to: 80) == nil)
        mac.run(20, model: model)
        #expect(mac.chargerOff, "the helper acted on a request the app never heard back about")
        #expect(model.helper != .connected, "the app knows its link is broken")
        model.stopDischarge()
        mac.run(120, model: model)
        #expect(!mac.chargerOff, "the helper's heartbeat timeout switched it back on")
        #expect(mac.watchdogActions.contains(.heartbeatLost))
    }

    /// When the link recovers, the app learns the helper's real state from the next reply.
    @Test func afterTimeoutsTheAppCatchesUpWhenRepliesReturn() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 90
        let model = start(mac)
        mac.run(20, model: model)
        mac.replyDelay = 5
        _ = model.startDischarge(to: 80)
        mac.run(40, model: model)
        mac.replyDelay = 0
        mac.run(30, model: model)
        #expect(model.helper == .connected)
        #expect(model.chargerHeldOff == mac.chargerOff, "the app's view matches the hardware again")
        #expect(mac.repliesInTransit == 0)
    }
}
