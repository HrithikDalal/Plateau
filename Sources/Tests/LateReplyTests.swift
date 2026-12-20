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
    /// while its link was in error the app only polled status, so neither the discharge's heartbeats
    /// nor the Stop reached the helper, and the helper's own 90 s timeout switched the charger back on.
    /// Now the retry carries the wanted state (`HelperLink.pollRequest`): the Stop arrives within a
    /// retry slot (5 s), and the helper's watchdog never has to step in.
    @Test func repliesThatAlwaysTimeOutNeverStrandTheCharger() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 90
        let model = start(mac)
        mac.run(20, model: model)
        #expect(model.startDischarge(to: 80) == nil)
        mac.run(10, model: model)
        #expect(model.chargerHeldOff, "the discharge was confirmed before the replies stopped")
        mac.replyDelay = 5
        mac.run(20, model: model)
        #expect(mac.chargerOff, "the discharge goes on while the confirmation lasts")
        #expect(model.helper != .connected, "the app knows its link is broken")
        model.stopDischarge()
        var backOnAfter: TimeInterval?
        var waited: TimeInterval = 0
        mac.run(30, model: model) {
            waited += 5
            if backOnAfter == nil, !mac.chargerOff { backOnAfter = waited }
        }
        #expect(!mac.chargerOff, "the Stop reached the helper")
        #expect((backOnAfter ?? .infinity) <= 10, "within a retry slot or two, not the helper's 90 s")
        #expect(!mac.watchdogActions.contains(.heartbeatLost), "the helper's timeout wasn't what did it")
        mac.run(120, model: model)
        #expect(!mac.chargerOff && !mac.watchdogActions.contains(.heartbeatLost))
    }

    /// Behaviour change pinned: with every reply timing out, the retries keep the helper's heartbeat
    /// fed, so a discharge isn't ended by the helper's 90 s timeout. It ends on the app's side instead:
    /// the app's last confirmation of "charger off" expires after the same 90 s, macOS's "unplugged"
    /// then reads as a real unplug, the discharge stops, and the next retry switches the charger on.
    /// Off the 5 s grid too (engineer r3 minor 1): 4, 7 and 20 s readings end it from the app side as well.
    @Test(arguments: [5.0, 4.0, 7.0, 20.0])
    func aBlindDischargeEndsFromTheAppSideNotTheHelpersTimeout(every step: TimeInterval) {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 90
        let model = start(mac)
        mac.run(20, every: step, model: model)
        #expect(model.startDischarge(to: 50) == nil)
        mac.run(5, model: model)
        mac.replyDelay = 5
        mac.run(60, every: step, model: model)
        #expect(mac.chargerOff, "the retries keep the discharge going past the first failures")
        mac.run(60, every: step, model: model)
        #expect(!mac.chargerOff, "about 90 s after the last reply heard, the app gives the charger back")
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(!mac.watchdogActions.contains(.heartbeatLost))
    }

    /// Behaviour change pinned: a discharge whose start is never confirmed (its reply times out) ends
    /// within seconds. Without a confirmation the app takes macOS's "unplugged" as a real unplug (as
    /// before), and the retry now tells the helper so, instead of leaving the charger off until the
    /// helper's 90 s timeout.
    @Test func aDischargeNeverConfirmedEndsWithinSeconds() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 90
        let model = start(mac)
        mac.run(20, model: model)
        mac.replyDelay = 5
        #expect(model.startDischarge(to: 80) == nil)
        #expect(mac.chargerOff, "the helper acted on a request the app never heard back about")
        mac.run(15, model: model)
        #expect(!mac.chargerOff, "the unconfirmed discharge ended and the retry switched the charger on")
        #expect(!model.chargerHeldOff && model.controller.manualDischargeTarget == nil)
        #expect(!mac.watchdogActions.contains(.heartbeatLost))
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
