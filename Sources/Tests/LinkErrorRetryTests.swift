import Foundation
import Testing

/// Engineer round 1, MAJOR: while the link is in error the app's policy reads as disabled, so its rules
/// compute a state as if nothing were allowed. The retry must not carry that state: it repeats the last
/// state sent while connected, and the only change it takes is the charger coming back on.
@Suite("Link error: the retry never switches the charger off anew or releases a pause")
@MainActor
struct LinkErrorRetryTests {
    func chieWrites(_ mac: FakeMac, from start: Int) -> [String] {
        mac.smc.writes[start...].filter { $0.key == "CHIE" }.map { $0.bytes == [0x08] ? "off" : "on" }
    }

    @Test func aDischargeThatWasntRunningDoesntStart() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true))
        mac.level.percent = 95
        var hooks = mac.hooks
        hooks.readSystemLimit = { SystemChargeLimit(.none) }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(120, model: model)
        #expect(!mac.chargerOff, "connected, macOS has no limit: the limit in force is 100%, nothing to discharge")
        let start = mac.smc.writes.count
        mac.replyDelay = 5
        mac.run(120, model: model)
        #expect(!chieWrites(mac, from: start).contains("off"))
        #expect(!mac.chargerOff)
    }

    @Test func aRunningAutomaticDischargeIsntToggled() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 90
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(20, model: model)
        let start = mac.smc.writes.count
        mac.replyDelay = 5
        mac.run(300, model: model)
        let writes = chieWrites(mac, from: start)
        #expect(!writes.contains("off"), "\(writes)")
        #expect(writes.count <= 1, "at most the charger coming back on: \(writes)")
    }

    @Test func aHeatPauseHoldsThroughABlip() {
        let mac = FakeMac(policy: WritePolicy(chargeInhibit: true))
        mac.smc.keys["CHTE"] = ("ui32", [0, 0, 0, 0])
        mac.level.percent = 60
        mac.temperatureC = 41
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.settings.heatProtectionEnabled = true
        mac.run(20, model: model)
        let paused = mac.smc.keys["CHTE"]!.bytes
        #expect(paused != [0, 0, 0, 0], "connected and too warm: charging paused")
        mac.replyDelay = 5
        var released = false
        mac.run(50, model: model) { if mac.smc.keys["CHTE"]!.bytes == [0, 0, 0, 0] { released = true } }
        #expect(!released, "the pause was released while replies timed out")
    }

    @Test func aStopStillGetsThrough() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        mac.level.percent = 90
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 60)
        mac.run(20, model: model)
        #expect(mac.chargerOff)
        mac.replyDelay = 5
        mac.run(10, model: model)
        model.run(.stopDischarge)
        mac.run(15, model: model)
        #expect(!mac.chargerOff, "a Stop reaches the helper while replies time out")
    }

    /// The pure rule, without a model.
    @Test func theRetryRepeatsTheConnectedStateAndOnlyLetsTheChargerBackOn() throws {
        var link = HelperLink()
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        link.absorb(HelperResponse(ok: true, policy: WritePolicy(adapterControl: true, chargeInhibit: true)), now: t0)
        let held = AppliedState(allowCharging: false, adapterEnabled: false, led: .system, holdOnDisconnect: false)
        _ = link.stateToSend(held, now: t0)
        link.absorbFailure("timed out", notInstalled: false)
        // The degraded state wants charging allowed and the charger on, and a different LED.
        let degraded = AppliedState(allowCharging: true, adapterEnabled: true, led: .off, holdOnDisconnect: true)
        let r1 = link.pollRequest(wanted: degraded, now: t0.addingTimeInterval(5))
        #expect(r1.command == .apply)
        // The charger comes back on, and the pause that came with it goes too (engineer r2 MAJOR).
        #expect(r1.state == AppliedState(allowCharging: true, adapterEnabled: true, led: .system, holdOnDisconnect: false))
        // Wanting the charger off again doesn't switch it off anew.
        let r2 = link.pollRequest(wanted: held, now: t0.addingTimeInterval(10))
        #expect(r2.state?.adapterEnabled == true)
        // Past the helper's watchdog with no reply: status only, so the watchdog can restore the defaults.
        #expect(link.pollRequest(wanted: held, now: t0.addingTimeInterval(HelperIPC.heartbeatTimeout + 1)).command == .status)
        // Never connected: a status poll.
        var fresh = HelperLink()
        fresh.absorbFailure("timed out", notInstalled: false)
        #expect(fresh.pollRequest(wanted: held, now: t0).command == .status)
    }
}

/// Engineer round 1, minor 4: a wall clock set back must not stop the heartbeat until it catches up.
@Suite("Link: a clock set back doesn't stop the heartbeat")
struct LinkClockSetBackTests {
    let t0 = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func aStatusPollIsDueRightAway() {
        let link = HelperLink()
        #expect(!link.statusPollDue(lastCheck: t0, now: t0 + 1), "in step: not due yet")
        #expect(link.statusPollDue(lastCheck: t0, now: t0 - 3600), "set back an hour: due now, not in an hour")
    }

    @Test func theStateIsSentAgainRightAway() {
        var link = HelperLink()
        link.absorb(HelperResponse(ok: true), now: t0)
        #expect(link.connection == .connected)
        let state = AppliedState(adapterEnabled: false)
        #expect(link.stateToSend(state, now: t0) == state)
        #expect(link.stateToSend(state, now: t0 + 1) == nil, "in step: an unchanged state waits for the heartbeat")
        #expect(link.stateToSend(state, now: t0 - 3600) == state, "set back an hour: the heartbeat goes now")
    }
}

/// Engineer r2 MAJOR: a pause carried from a discharge isn't held by the retry for good.
@Suite("Link error: the retry can't hold charging paused past the watchdog")
@MainActor
struct RetryPauseBoundTests {
    @Test func aPauseHeldInStateIsntKeptAliveByTheRetry() {
        var link = HelperLink()
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        link.absorb(HelperResponse(ok: true, policy: WritePolicy(chargeInhibit: true)), now: t0)
        let paused = AppliedState(allowCharging: false, adapterEnabled: true)   // sailing, say
        _ = link.stateToSend(paused, now: t0)
        link.absorbFailure("timed out", notInstalled: false)
        #expect(link.pollRequest(wanted: AppliedState(), now: t0 + 30).state == paused, "within the watchdog's time: unchanged")
        #expect(link.pollRequest(wanted: AppliedState(), now: t0 + 120).command == .status, "past it: nothing held by retries")
        link.absorb(HelperResponse(ok: true), now: t0 + 130)
        link.absorbFailure("timed out", notInstalled: false)
        #expect(link.pollRequest(wanted: AppliedState(), now: t0 + 135).command == .apply, "a new reply starts the window again")
    }

    @Test func aStopLateInAnOutageIsSentAtOnceAndOnlyOnce() {
        var link = HelperLink()
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        link.absorb(HelperResponse(ok: true, policy: WritePolicy(adapterControl: true)), now: t0)
        _ = link.stateToSend(AppliedState(allowCharging: false, adapterEnabled: false), now: t0)   // a discharge
        link.absorbFailure("timed out", notInstalled: false)
        let stillDischarging = AppliedState(allowCharging: false, adapterEnabled: false)
        #expect(link.pollRequest(wanted: stillDischarging, now: t0 + 105).command == .status, "past the bound: nothing held")
        let release = link.pollRequest(wanted: AppliedState(), now: t0 + 105)
        #expect(release.command == .apply, "the Stop goes at once, not with the watchdog")
        #expect(release.state?.adapterEnabled == true && release.state?.allowCharging == true)
        #expect(link.pollRequest(wanted: AppliedState(), now: t0 + 110).command == .status, "once: it can't keep the watchdog away")
    }

    @Test func aRetryNeverAsksTheHelperToHoldAfterTheAppGoes() {
        var link = HelperLink()
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        link.absorb(HelperResponse(ok: true, policy: WritePolicy(chargeInhibit: true)), now: t0)
        let kept = AppliedState(allowCharging: false, adapterEnabled: true, holdOnDisconnect: true)
        _ = link.stateToSend(kept, now: t0)
        link.absorbFailure("timed out", notInstalled: false)
        let retry = link.pollRequest(wanted: kept, now: t0 + 10)
        #expect(retry.command == .apply && retry.state?.allowCharging == false, "the pause is repeated")
        #expect(retry.state?.holdOnDisconnect == false, "but not kept past the watchdog")
    }

    @Test func handingBackForgetsTheConnectedState() {
        var link = HelperLink()
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        link.absorb(HelperResponse(ok: true, policy: WritePolicy(adapterControl: true)), now: t0)
        _ = link.stateToSend(AppliedState(allowCharging: false, adapterEnabled: false), now: t0)
        link.handBack()
        link.absorbFailure("timed out", notInstalled: false)
        #expect(link.pollRequest(wanted: AppliedState(), now: t0 + 5).command == .status, "nothing to repeat after a hand-back")
    }

    @Test func aClockSetBackDoesntStretchAConfirmedOff() {
        var link = HelperLink()
        let t0 = Date(timeIntervalSinceReferenceDate: 10_000)
        link.absorb(HelperResponse(ok: true, applied: AppliedState(allowCharging: false, adapterEnabled: false)), now: t0)
        #expect(link.chargerHeldOff(now: t0 + 1))
        #expect(!link.chargerHeldOff(now: t0 - 3600))
    }
}

/// Code r4 MINOR 1 on helper-next: the retry carries the release, so a link error ends an automatic
/// discharge within seconds, not at the helper's watchdog.
@Suite("Link error: automatic discharge ends within seconds")
@MainActor
struct LinkErrorAutomaticDischargeTests {
    @Test func theRetryLetsTheChargerBackOn() {
        let mac = FakeMac()
        mac.level.percent = 95
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(mac.chargerOff)
        mac.replyDelay = 30
        mac.run(30, model: model)
        #expect(!mac.chargerOff, "back on within seconds of the link error")
        #expect(!mac.watchdogActions.contains(.heartbeatLost))
    }
}
