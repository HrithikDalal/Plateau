import Foundation
import Testing

/// Stands between the app and the fake helper. Holds chosen requests (the app's serial queue is
/// behind, or the helper is slow), loses replies, or changes the policy a reply carries.
@MainActor
final class Gate {
    typealias Done = @MainActor (Result<HelperResponse, Error>) -> Void
    var pmsetFails = false
    var holds: ((HelperRequest) -> Bool)?
    var losesReply: ((HelperRequest) -> Bool)?
    var policy: WritePolicy?
    /// A setup check has the helper: changes are refused and the preferences aren't reported.
    var checking = false
    var onStopCheck: (() -> Void)?
    var onCheckStatus: (() -> Void)?
    var held: [(req: HelperRequest, done: Done, send: @MainActor (HelperRequest, @escaping Done) -> Void)] = []
    func pass(_ req: HelperRequest, _ done: @escaping Done, _ send: @escaping @MainActor (HelperRequest, @escaping Done) -> Void) {
        if let h = holds, h(req) { held.append((req, done, send)); return }
        // The app sends one request at a time, in order: a later one never overtakes one still queued.
        if holds == nil || req.command == .setMacOSLimit, !held.isEmpty { release() }
        if let l = losesReply, l(req) { send(req) { _ in done(.failure(HelperClient.ClientError.io("timed out"))) }; return }
        if req.command == .stopCheck { onStopCheck?() }
        if req.command == .checkStatus { onCheckStatus?() }
        if checking {
            let refused = [.setMacOSLimit, .apply, .restoreMacOSLimit].contains(req.command)
            send(refused ? HelperRequest(command: .status) : req) { r in
                done(r.map { var x = $0; x.macOSLimitPrefs = nil; if refused { x.ok = false; x.error = SetupCheckRunner.checkRunning }; return x })
            }
            return
        }
        if let policy {
            if req.command == .setMacOSLimit, !policy.macOSChargeLimit {
                var r = HelperResponse(ok: false, error: "Setting macOS's Charge Limit is disabled in the write policy"); r.policy = policy
                done(.success(r)); return
            }
            send(req) { r in done(r.map { var x = $0; x.policy = policy; return x }) }; return
        }
        send(req, done)
    }
    /// The helper gets the held requests now.
    func release() { holds = nil; let h = held; held = []; for x in h { x.send(x.req, x.done) } }
    /// The next held request times out without reaching the helper.
    func failFirst() { let x = held.removeFirst(); x.done(.failure(HelperClient.ClientError.io("timed out"))) }
}

@Suite("Pause and heat: sequences that broke an earlier build")
@MainActor
struct PauseSequenceTests {
    private func hot(_ m: PausingMac) {
        m.model.settings.heatProtectionEnabled = true; m.model.settings.maxTemperatureC = 35; m.mac.temperatureC = 37
    }

    @Test func aSlowHelpersPauseIsStillPutBack() {
        let m = PausingMac()
        m.mac.replyDelay = 3
        m.model.startPause(); m.run(10)
        m.mac.replyDelay = 0
        m.run(30)
        m.reach(61); m.run(600)
        #expect(m.prefs.values.limit == 80 || m.model.controller.macOSLimitLiftedFrom == 80, "user's 80 lost")
        #expect(m.model.limitInForce == 80)
        m.model.shutdown(); m.relaunch(); m.run(60)
        #expect(m.prefs.values.limit == 80)
    }
    @Test func aHeatPauseWhoseReplyWasLostIsPutBack() {
        let m = PausingMac(); hot(m)
        m.gate.losesReply = { $0.command == .setMacOSLimit }
        m.run(5); m.gate.losesReply = nil
        m.run(5); m.reach(61); m.mac.temperatureC = 30; m.run(900)
        #expect(m.prefs.values.limit == 80 && m.model.limitInForce == 80)
    }
    /// The helper can't be reached for a moment: the heat pause stays, on the limit that's still there.
    @Test func aHeatPauseGoesOnThroughALostReply() {
        let m = PausingMac(); hot(m)
        m.run(5); m.reach(61); m.run(60)
        #expect(m.model.controller.heatHoldAt == 61 && m.prefs.values.limit == 61)
        let writes = m.prefs.writes.count
        m.gate.losesReply = { _ in true }
        for _ in 0..<12 where m.model.helper == .connected { m.run(5) }
        guard case .error = m.model.helper else { Issue.record("the link never failed"); return }
        m.run(5)
        #expect(m.model.controller.heatHoldAt == 61)
        m.gate.losesReply = nil; m.run(60)
        #expect(m.model.controller.heatHoldAt == 61 && m.prefs.values.limit == 61 && m.prefs.writes.count == writes)
    }
    @Test func aTopUpWhoseReplyWasLostIsPutBack() {
        let m = PausingMac()
        m.gate.losesReply = { $0.command == .setMacOSLimit }
        m.model.startTopUp(); m.gate.losesReply = nil
        m.run(5); m.reach(61); m.run(900)
        #expect(m.prefs.values.limit == 100 && m.model.controller.topUpActive, "it was carried out, so the Top up goes on")
        m.model.stopTopUp(); m.run(30)
        #expect(m.prefs.values.limit == 80)
    }

    @Test func aLimitLoweredMidChargeSurvivesAPause() {
        let m = PausingMac(limit: 90)
        m.model.setLimit(80); m.run(60)
        m.model.startPause()
        m.reach(61); m.run(60); m.model.stopPause(); m.run(60)
        #expect(m.prefs.values.limit == 80, "user chose 80")
    }
    @Test func aPauseAfterAStoppedTopUpKeepsYourLimit() {
        let m = PausingMac(limit: 80)
        m.model.startTopUp(); m.reach(61); m.run(60)
        m.model.stopTopUp(); m.run(60)
        m.model.startPause(); m.reach(62); m.run(60)
        m.model.stopPause(); m.run(60)
        #expect(m.prefs.values.limit == 80)
    }
    @Test func aLimitLoweredMidChargeSurvivesHeatProtection() {
        let m = PausingMac(limit: 90)
        m.model.setLimit(80); m.run(60)
        hot(m); m.run(10); m.reach(61); m.run(60); m.mac.temperatureC = 30; m.run(400)
        #expect(m.prefs.values.limit == 80)
    }
    @Test func heatAfterAStoppedTopUpKeepsYourLimit() {
        let m = PausingMac(limit: 80)
        m.model.startTopUp(); m.reach(61); m.run(60); m.model.stopTopUp(); m.run(60)
        hot(m); m.run(10); m.reach(62); m.run(60); m.mac.temperatureC = 30; m.run(400)
        #expect(m.prefs.values.limit == 80)
    }
    @Test func aLimitLoweredMidChargeSurvivesATopUp() {
        let m = PausingMac(limit: 90)
        m.model.setLimit(80); m.run(60); m.model.startTopUp(); m.reach(61); m.run(60); m.model.stopTopUp(); m.reach(62); m.run(60)
        #expect(m.prefs.values.limit == 80)
    }

    @Test func aSystemSettingsLimitNotTakenYetSurvivesAPause() {
        let m = PausingMac(limit: 90)
        m.prefs.values = MCLValues(featureState: 1, limit: 80); m.prefs.notifyChanged()     // System Settings, mid-charge
        m.run(90); m.model.startPause(); m.reach(61); m.run(60); m.model.stopPause(); m.run(60)
        #expect(m.prefs.values.limit == 80)
    }
    @Test func aSystemSettingsLimitNotTakenYetSurvivesHeat() {
        let m = PausingMac(limit: 90); m.model.settings.heatProtectionEnabled = true; m.model.settings.maxTemperatureC = 35; m.run(5)
        m.prefs.values = MCLValues(featureState: 1, limit: 80); m.prefs.notifyChanged()
        m.run(30); m.mac.temperatureC = 37; m.run(10); m.reach(61); m.run(60); m.mac.temperatureC = 30; m.run(400)
        #expect(m.prefs.values.limit == 80)
    }

    @Test func quittingRightAfterResumePutsYourLimitBack() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        m.gate.holds = { $0.command == .setMacOSLimit }
        m.model.stopPause()                                    // put-back waits in the app's queue
        m.gate.holds = nil                                     // the quit's own request would get through
        m.model.shutdown()
        m.gate.held = []                                       // the process is gone with its queue
        m.relaunch(); m.run(120)
        #expect(m.prefs.values.limit == 80)
    }
    @Test func aCrashBeforeThePutBackWasSentIsRepairedAtLaunch() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        m.gate.holds = { $0.command == .setMacOSLimit }
        m.mac.cablePluggedIn = false; m.mac.amperageMA = -1000; m.run(5)
        m.gate.holds = nil; m.gate.held = []
        m.relaunch(); m.run(120)
        #expect(m.prefs.values.limit == 80)
    }
    @Test func quittingWhileThePauseIsStillQueuedKeepsYourLimit() {
        let m = PausingMac()
        m.gate.holds = { $0.command == .setMacOSLimit && $0.macOSLimit == 61 }
        m.model.startPause()
        m.model.shutdown()                                     // synchronous, on its own connection
        m.gate.release()                                       // the queued pause reaches the helper after it
        m.relaunch(); m.reach(61); m.run(120)
        #expect(m.prefs.values.limit == 80)
    }

    @Test func heatWhileMacOSChargesToFullPausesForTheUsualTime() {
        for both in [false, true] {
            let m = PausingMac(limit: 80, percent: 85, policy: WritePolicy(adapterControl: true, macOSChargeLimit: both))
            m.run(90)
            m.model.settings.heatProtectionEnabled = true; m.model.settings.maxTemperatureC = 35; m.mac.temperatureC = 37
            var off = 0, runs: [Int] = [], cur = 0
            m.mac.run(1800, model: m.model) {
                m.mac.amperageMA = m.mac.chargerOff ? -2000 : 3000
                if m.mac.chargerOff { off += 5; cur += 5 } else if cur > 0 { runs.append(cur); cur = 0 }
            }
            #expect((runs.first ?? 0) >= 290, "a heat pause lasts 5 minutes; limit policy \(both)")
        }
    }

    /// macOS charges past the limit a pause holds: the pause doesn't claim to be one, it ends and says so.
    @Test func aPauseMacOSChargesPastEndsAndSaysSo() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        #expect(m.model.macOSHoldsPause)
        for p in [62, 63] { m.mac.level.percent = p; m.mac.charging = true; m.mac.amperageMA = 3000; m.run(60) }
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 80)
        #expect(m.model.lastActionMessage == "Charging isn't paused: macOS didn't hold the limit at 61%. Your 80% limit comes back.")
    }

    /// macOS had the pause's limit and then reports a higher one again (its own service restarted, say).
    @Test func aPauseWhoseLimitMacOSDropsAgainEnds() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        m.prefs.reported = 80; m.run(90)
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 80)
        #expect(m.model.lastActionMessage == "Charging isn't paused: macOS didn't hold the limit at 61%. Your 80% limit comes back.")
    }

    /// macOS never takes the pause's limit and reports none at all, so there's no higher one to see either.
    @Test func aPauseMacOSNeverReportsEnds() {
        let m = PausingMac()
        m.prefs.dropsPending = true
        m.model.startPause(); m.run(60)
        m.prefs.reported = nil
        m.reach(61); m.run(200)
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 80)
        #expect(m.model.lastActionMessage == "Charging isn't paused: macOS didn't hold the limit at 61%. Your 80% limit comes back.")
    }

    /// Another limit is chosen in System Settings before macOS took the pause's: the pause's isn't waited
    /// for any more, so nothing says later that macOS didn't take it.
    @Test func aPauseReplacedInSystemSettingsIsntReportedAsNotTaken() {
        let m = PausingMac()
        m.model.startPause(); m.run(60)
        m.prefs.values = MCLValues(featureState: 1, limit: 90); m.prefs.notifyChanged()
        m.run(30)
        #expect(m.model.controller.pausedAt == nil && m.model.lastActionMessage?.contains("changed to 90%") == true)
        m.model.dismissActionMessage()
        m.reach(61)
        for _ in 0..<60 { m.run(10); #expect(m.model.lastActionMessage == nil) }
        #expect(m.prefs.values.limit == 90 && m.model.limitInForce == 90)
    }

    /// The answer got lost though the change was made: Plateau asks again within seconds, not at the next
    /// 30-second heartbeat.
    @Test func afterALostReplyThePauseIsConfirmedWithinSeconds() {
        let m = PausingMac()
        m.gate.losesReply = { $0.command == .setMacOSLimit }
        m.model.startPause(); m.gate.losesReply = nil
        #expect(m.model.pauseTitle == "Pausing charging…")
        m.run(10)
        #expect(m.model.controller.holdLanded(at: 61) && m.model.pauseTitle == "Charging pauses at 61%")
    }

    /// Holding the limit failed for heat protection: the charger switch does it, until the next unplug.
    @Test func unpluggingGivesTheHeatHoldAnotherChance() {
        let m = PausingMac(); hot(m)
        m.prefs.failWrites = true; m.run(10)
        #expect(m.mac.chargerOff && m.prefs.values.limit == 80)
        m.prefs.failWrites = false; m.mac.temperatureC = 30; m.run(400)
        #expect(!m.mac.chargerOff)
        m.mac.cablePluggedIn = false; m.mac.charging = false; m.mac.amperageMA = -2000; m.run(400)
        m.mac.cablePluggedIn = true; m.mac.charging = true; m.mac.amperageMA = 3000; m.mac.temperatureC = 37; m.run(10)
        #expect(!m.mac.chargerOff && m.prefs.values.limit == 61)
    }

    /// macOS charged past a heat pause's limit, so the charger switch took over: the next pause uses it
    /// straight away instead of trying the limit again.
    @Test func afterTheSwitchTookOverTheNextHeatPauseUsesItToo() {
        let m = PausingMac(); hot(m)
        m.run(5); m.reach(61); m.run(60)
        m.mac.level.percent = 62; m.mac.charging = true; m.mac.amperageMA = 3000; m.run(10)
        #expect(m.mac.chargerOff && m.prefs.values.limit == 80)
        let writes = m.prefs.writes.count
        m.mac.run(1500, model: m.model) { m.mac.amperageMA = m.mac.chargerOff ? -2000 : 3000 }
        #expect(m.prefs.writes.count == writes)
    }

    /// An answer that was overtaken by a newer one says what the preferences held before it.
    @Test func anOvertakenAnswerDoesntBringThePausesLimitBack() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        m.mac.replyDelay = 1.5; m.model.refreshHelper(force: true)
        m.mac.replyDelay = 0; m.model.stopPause()
        #expect(m.prefs.values.limit == 80 && m.model.limitInForce == 80)
        m.run(5)
        #expect(m.model.link.macOSLimitPrefs?.limit == 80 && m.model.limitInForce == 80)
    }

    /// macOS's limit switched off during a pause: a limit chosen in Plateau then switches it on at once, and
    /// checks aren't held up by the limit that waits to be put back.
    @Test func withTheLimitSwitchedOffDuringAPauseAChosenLimitIsSet() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        m.prefs.values = MCLValues(featureState: 2, limit: 61); m.prefs.notifyChanged(); m.run(40)
        #expect(m.model.controller.pausedAt == nil && m.model.controller.macOSLimitLiftedFrom == 80)
        #expect(!m.model.macOSLimitLiftInUse)
        #expect(m.model.pauseBlocker?.short == "Limit is off")
        m.model.setLimit(90); m.run(10)
        #expect(m.prefs.values == MCLValues(featureState: 1, limit: 90) && m.model.controller.macOSLimitLiftedFrom == nil)
    }

    /// Asking again after a refusal is tried at once.
    @Test func aPauseAskedForAgainAfterARefusalIsSentAtOnce() {
        let m = PausingMac()
        m.prefs.failWrites = true; m.model.startPause()
        #expect(m.model.controller.pausedAt == nil && m.prefs.values.limit == 80)
        m.prefs.failWrites = false; m.model.startPause()
        #expect(m.prefs.values.limit == 61)
    }

    @Test func enteringTheSimulatorPutsYourLimitBack() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        m.model.simulation = true; m.run(3600)
        #expect(m.prefs.values.limit == 80)
        m.model.simulation = false; m.run(60)
        #expect(m.prefs.values.limit == 80)
    }

    @Test func aLostReplyBeforeSleepStillEndsTheHeatPause() {
        let m = PausingMac(); hot(m); m.run(10); m.reach(61); m.run(65)
        m.gate.losesReply = { _ in true }
        for _ in 0..<8 where m.model.canSetMacOSLimit { m.run(5) }
        m.gate.losesReply = nil
        m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 80)
        m.mac.now += 8 * 3600; m.model.systemDidWake(); m.run(60)
        #expect(m.prefs.values.limit == 80)
    }

    @Test func aSliderChangeIsntUndoneByAnOlderPutBack() {
        let m = PausingMac()
        m.model.startPause(); m.reach(61); m.run(60)
        m.gate.holds = { $0.command == .setMacOSLimit }
        m.model.stopPause(); m.model.setLimit(90)
        m.gate.holds = nil
        m.gate.failFirst(); m.gate.release(); m.run(5)
        m.run(120)
        #expect(m.prefs.values.limit == 90, "the user's newest choice")
    }
    @Test func aSliderChangeSurvivesAPauseThatFails() {
        let m = PausingMac()
        m.gate.holds = { $0.command == .setMacOSLimit }
        m.model.startPause(); m.model.setLimit(90)
        m.gate.holds = nil; m.gate.failFirst(); m.run(120)
        #expect(m.prefs.values.limit == 61 && m.model.limitInForce == 90, "no answer isn't a no: the pause is asked for again")
        m.model.stopPause(); m.reach(61); m.run(60)
        #expect(m.prefs.values.limit == 90)
    }

    @Test func pausingAgainAfterARefusalReallyPauses() {
        let m = PausingMac()
        m.prefs.failWrites = true; m.model.startPause(); m.prefs.failWrites = false; m.run(5)
        #expect(m.model.startPause() == nil)
        m.run(10)
        #expect(m.prefs.values.limit == 61 || !m.model.pauseTitle.hasPrefix("Charging paused"), "nothing was sent, the battery charges")
        m.run(10); m.reach(62); m.run(10)
    }

    @Test func aHeatPauseSitsOutAShortHelperOutage() {
        let m = PausingMac(); hot(m); m.run(10); m.reach(61); m.run(60)
        m.mac.helperDown = true; m.run(35); m.mac.helperDown = false; m.run(30)
        #expect(!m.mac.chargerOff)
        m.run(400)
    }

    @Test func aPauseMacOSChargesPastIsntCalledPaused() {
        let m = PausingMac(); m.model.startPause(); m.reach(61); m.run(60)
        m.mac.charging = true; m.mac.amperageMA = 3000
        for p in 62...66 { m.mac.level.percent = p; m.run(60) }
        #expect(!(m.model.isEnforced && m.model.statusTitle == "Charging paused"))
        #expect(!m.model.pauseTitle.hasPrefix("Charging paused"))
        let h = PausingMac(); hot(h); h.run(10); h.reach(61); h.run(60); h.mac.charging = true; h.mac.amperageMA = 3000
        for p in 62...66 { h.mac.level.percent = p; h.run(120) }
        #expect(h.mac.chargerOff && h.prefs.values.limit == 80, "too hot and macOS charges on: the charger switch")
    }

    @Test func resumingWorksWhileMacOSsReportCantBeRead() {
        let m = PausingMac(); m.model.startPause(); m.reach(61); m.run(60)
        m.gate.pmsetFails = true; m.model.stopPause(); m.run(600)
        #expect(m.prefs.values.limit == 80)
    }

    @Test func aSlowChargerDoesntEndAPause() {
        let m = PausingMac(); m.model.startPause(); m.run(16 * 60)
        #expect(m.model.controller.pausedAt == 61)
    }

    @Test func aLimitCheckUndoneMidPauseIsSaidTruthfully() {
        let m = PausingMac(); m.model.startPause(); m.reach(61); m.run(60)
        m.gate.policy = WritePolicy(adapterControl: true)
        m.prefs.values = MCLValues(featureState: 1, limit: 80); m.prefs.reported = 80; m.mac.charging = true; m.mac.amperageMA = 3000   // helper's undo
        m.run(120)
        #expect(!m.model.pauseTitle.hasPrefix("Charging paused"))
        #expect(!m.model.notices.contains { $0.contains("still 80%") })
    }
    @Test func aLimitCheckRevokedMidHeatPauseDoesntUseBothWays() {
        let m = PausingMac(); hot(m); m.run(10); m.reach(61); m.run(60)
        m.gate.policy = WritePolicy(adapterControl: true); m.run(40)
        #expect(!(m.mac.chargerOff && m.prefs.values.limit == 61))
        m.run(900)
    }

    @Test func chargingToFullOnceDuringAPauseEndsAtYourLimit() {
        let m = PausingMac(); m.model.startPause(); m.reach(61); m.run(60)
        m.prefs.values = MCLValues(featureState: 2, limit: 61); m.prefs.reported = nil; m.mac.charging = true; m.mac.amperageMA = 3000
        m.run(120)
        m.prefs.values = MCLValues(featureState: 1, limit: 61); m.prefs.reported = 61; m.run(120)
        #expect(m.prefs.values.limit == 80)
    }

    @Test func aLimitSetInSystemSettingsUnderThePauseIsKept() {
        let m = PausingMac(limit: 95, percent: 84); m.model.startPause(); m.reach(85); m.run(60)
        m.prefs.values = MCLValues(featureState: 1, limit: 80); m.prefs.reported = 80; m.run(180)
        #expect(m.model.limitInForce == 80)
        m.model.stopPause(); m.run(10)
        #expect(m.prefs.values.limit == 80)
    }

    @Test func aCrashBeforeThePauseWasSentLeavesNoTrace() {
        let m = PausingMac()
        m.gate.holds = { $0.command == .setMacOSLimit }; m.model.startPause(); m.gate.holds = nil; m.gate.held = []
        m.relaunch(); m.run(60)
        #expect(m.prefs.values.limit == 80 && m.model.lastActionMessage == nil)
    }
    // the put-back worked but its reply was lost.
    @Test func aPutBackWhoseReplyWasLostIsntCalledAChange() {
        let m = PausingMac(); m.model.startPause(); m.reach(61); m.run(60)
        m.gate.losesReply = { $0.command == .setMacOSLimit }; m.model.stopPause(); m.gate.losesReply = nil
        m.run(60)
        #expect(m.prefs.values.limit == 80 && m.model.controller.macOSLimitLiftedFrom == nil)
        #expect(m.model.lastActionMessage?.contains("changed to 80%") != true, "nobody changed it")
    }
    @Test func aTopUpResumedDuringAFailureGoesOnLater() {
        let m = PausingMac(percent: 85); m.mac.charging = false; m.mac.amperageMA = 0
        m.model.startTopUp(); m.reach(90); m.run(10); m.model.startPause(); m.reach(91); m.run(10)
        m.prefs.failWrites = true; m.model.stopPause(); m.run(120)
        m.prefs.failWrites = false; m.run(60)
        #expect(m.prefs.values.limit == 100)
    }
    @Test func aLimitThatWasOffStaysOff() {
        let m = PausingMac(); m.prefs.values = MCLValues(featureState: nil, limit: nil); m.prefs.reported = nil; m.run(120)
        m.model.startPause(); m.reach(61); m.run(60); m.model.stopPause(); m.run(120)
        #expect(m.prefs.values.featureState != 1, "the limit was off")
    }
    @Test func aHeatPauseMacOSNeverTakesFallsBackToTheSwitch() {
        let m = PausingMac(limit: 100, percent: 52); hot(m); m.prefs.dropsPending = true
        for p in 53...83 { m.run(150); m.reach(p) }
        #expect(m.mac.chargerOff, "still hot: the charger switch pauses it")
        #expect(m.prefs.writes.count <= 2 && m.prefs.values.limit == 100)
    }
    @Test func aHeatPauseEndsForSleepWhileTheHelperIsUnreachable() {
        let m = PausingMac(); hot(m); m.run(10); m.reach(61); m.run(65)
        m.gate.losesReply = { _ in true }
        for _ in 0..<8 where m.model.canSetMacOSLimit { m.run(5) }
        m.gate.losesReply = nil                                // the helper answers again from here
        #expect(m.model.helper == .error("connection to the helper failed: timed out") || !m.model.canSetMacOSLimit)
        m.mac.replyDelay = 0.5
        m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 80, "asleep with the heat hold's limit")
    }
    // System Settings during a Top up, then a pause of that Top up.
    @Test func aSystemSettingsLimitDuringATopUpSurvivesAPause() {
        for heat in [false, true] {
            let m = PausingMac(limit: 80, percent: 60); m.model.startTopUp(); m.reach(61); m.run(70)
            m.prefs.values = MCLValues(featureState: 1, limit: 90); m.prefs.notifyChanged(); m.run(20)
            if heat { hot(m) } else { m.model.startPause() }
            m.run(10)
            #expect(m.prefs.values.limit == 90 || m.model.controller.macOSLimitLiftedFrom == 90, "the person's 90 forgotten")
            m.mac.temperatureC = 30; m.reach(62); m.run(400); m.model.stopPause(); m.model.stopTopUp(); m.reach(63); m.run(60)
            #expect(m.prefs.values.limit == 90)
        }
    }
    /// The limit still in force is shown until macOS takes the new one; choosing it again is a real choice.
    @Test func goingBackToTheOldLimitBeforeMacOSSwitchesIsSent() {
        let m = PausingMac(limit: 90)
        m.model.setLimit(70); m.run(60)
        #expect(m.prefs.values.limit == 70 && m.model.limitInForce == 90)
        m.model.setLimit(90)
        #expect(m.prefs.values.limit == 90)
        m.reach(61); m.run(60)
        #expect(m.prefs.reported == 90 && m.model.limitInForce == 90 && m.model.lastActionMessage == nil)
        let writes = m.prefs.writes.count
        m.model.setLimit(90); m.run(10)
        #expect(m.prefs.writes.count == writes, "already so: nothing to send")
    }
    // quit during a Top up, open again, pause.
    @Test func pausingAfterATopUpEndedByQuittingKeepsYourLimit() {
        let m = PausingMac(limit: 80); m.model.startTopUp(); m.reach(61); m.run(60)
        m.model.shutdown(); m.relaunch(); m.run(10)
        m.model.startPause(); m.reach(62); m.run(60); m.model.stopPause(); m.run(60)
        #expect(m.prefs.values.limit == 80)
    }
    // a heat hold on the charger's way in macOS's full charge, the hold then ends and macOS's limit...
    @Test func quittingAfterTheLimitCheckWasRevokedLeavesNothingBehind() {
        let m = PausingMac(); hot(m); m.run(10); m.reach(61); m.run(60)
        m.gate.policy = WritePolicy(adapterControl: true); m.run(40)
        m.model.shutdown()
        #expect(!m.mac.chargerOff)
        m.gate.policy = nil; m.mac.temperatureC = 30; m.relaunch(); m.run(60); #expect(m.prefs.values.limit == 80)
    }
    // the sliders steps while both queued; unplug and replug; two pauses.
    @Test func pausingAndResumingQuicklyEndsWhereYouLeftIt() {
        let m = PausingMac(); m.mac.replyDelay = 1
        for _ in 0..<5 { m.model.startPause(); m.model.stopPause() }
        m.run(60); #expect(m.prefs.values.limit == 80)
        m.model.startPause(); m.model.stopPause(); m.model.startPause(); m.run(20)
        #expect(m.prefs.values.limit == 61 && m.model.controller.macOSLimitLiftedFrom == 80)
        m.model.setLimit(90); m.model.stopPause(); m.model.setLimit(70); m.run(30)
        #expect(m.prefs.values.limit == 70)
    }

    // pause, unplug, plug in again (macOS reports no limit on battery, as SAFETY says it can).
    @Test func unpluggingDuringAPauseShowsAndKeepsYourLimit() {
        let m = PausingMac(); m.model.startPause(); m.reach(61); m.run(60)
        m.mac.cablePluggedIn = false; m.mac.charging = false; m.mac.amperageMA = -2000; m.run(600)
        #expect(m.prefs.values.limit == 80); #expect(m.model.limitInForce == 80, "the slider and the gauge on battery")
        m.mac.level.percent = 58; m.run(5)
        m.mac.cablePluggedIn = true; m.mac.charging = true; m.mac.amperageMA = 3000; m.run(5)
        m.model.startPause(); m.reach(59); m.run(60); m.model.stopPause(); m.run(60)
        #expect(m.prefs.values.limit == 80)
    }
    @Test func replacingTheCableDuringAHeatPauseKeepsYourLimit() {
        let m = PausingMac(); hot(m); m.run(10); m.reach(61); m.run(60)
        m.mac.cablePluggedIn = false; m.mac.charging = false; m.mac.amperageMA = -2000; m.run(600)
        m.mac.level.percent = 58; m.run(5)
        m.mac.cablePluggedIn = true; m.mac.charging = true; m.mac.amperageMA = 3000; m.run(10)
        m.reach(59); m.run(60); m.mac.temperatureC = 30; m.run(400)
        #expect(m.prefs.values.limit == 80, "nobody touched anything but the cable")
        m.model.shutdown(); m.relaunch(); m.run(60); #expect(m.prefs.values.limit == 80)
    }
    @Test func aSystemSettingsLimitRightAfterATopUpStartedSurvives() {
        for heat in [true, false] {
            let m = PausingMac(limit: 80, percent: 60); m.model.startTopUp(); m.run(10)
            m.prefs.values = MCLValues(featureState: 1, limit: 95); m.prefs.notifyChanged(); m.run(5)
            if heat { hot(m); m.run(10); m.mac.temperatureC = 30 } else { m.model.startPause(); m.run(10) }
            m.reach(61); m.run(60); m.model.stopPause(); m.model.stopTopUp(); m.reach(62); m.run(60)
            #expect(m.prefs.values.limit == 95, "System Settings' 95")
        }
        let c = PausingMac(limit: 80, percent: 60); c.model.startTopUp(); c.run(10)      // control: no pause
        c.prefs.values = MCLValues(featureState: 1, limit: 95); c.prefs.notifyChanged(); c.run(15)
        c.reach(61); c.run(60); c.model.stopTopUp(); c.reach(62); c.run(60)
        #expect(c.prefs.values.limit == 95)
    }
    @Test func sleepWaitsForAQueuedPutBack() {
        let m = PausingMac(); hot(m); m.run(10); m.reach(61); m.run(310); m.mac.temperatureC = 30
        m.gate.holds = { $0.command == .setMacOSLimit }
        for _ in 0..<80 where m.gate.held.isEmpty { m.run(5) }
        m.gate.holds = nil; m.model.systemWillSleep()
        #expect(m.prefs.values.limit == 80)
        m.gate.release(); m.model.systemDidWake(); m.run(30); #expect(m.prefs.values.limit == 80)
    }

    // schedules and switches mid-pause
    @Test func schedulesDuringAPause() {
        let m = PausingMac(percent: 70); m.model.startPause(); m.reach(71); m.run(30)
        #expect(m.model.perform(.setChargeLimit(90)).contains("Sent")); m.run(30)
        #expect(m.model.perform(.topUp) == "Done"); m.run(30); #expect(m.prefs.values.limit == 100)
        #expect(m.model.perform(.pauseCharging).contains("Sent")); m.run(30)
        #expect(m.model.perform(.topUp) == "Done" && m.model.controller.pausedAt == nil, "resumes it"); m.run(30); #expect(m.prefs.values.limit == 100)
        #expect(m.model.perform(.pauseCharging).contains("Sent")); m.run(30)
        #expect(m.model.perform(.dischargeTo(60)) == "Done"); m.run(60)
        #expect(m.model.controller.pausedAt == nil && m.model.controller.macOSLimitLiftedFrom == 90, "the Top up goes on after it")
        m.model.stopTopUp(); m.run(30)
        #expect(m.prefs.values.limit == 90)
        m.model.stopDischarge(); m.model.startCalibration(); m.run(60); m.model.stopCalibration(); m.run(60)
        #expect(m.prefs.values.limit == 90)
    }
}

private struct RNG: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 {
        s &+= 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

private enum Ev: String, CaseIterable { case pause, resume, topup, stopTopup, slider, sysset, unplug, plug, hot, cool, down, up, sleepWake, crash, quit, simOn, simOff, discharge, stopDischarge, failOn, failOff, blind, sighted, calib, stopCalib, lost, wait, slow, fast, clockBack, clockOn, macUnreadable, macReadable }

@MainActor
private func fuzz(_ seed: UInt64, _ evs: [Ev], n: Int) -> (log: String, kinds: [Ev], bad: String?) {
    var g = RNG(s: seed)
    let m = PausingMac(limit: [70, 80, 90].randomElement(using: &g)!, percent: Int.random(in: 45...88, using: &g))
    var want = m.prefs.values.limit!
    var log = "seed \(seed) limit \(want) pct \(m.mac.level.percent!)"; var kinds: [Ev] = []; var hist: [Int] = []; var hotCharging = 0.0
    m.physics()
    var loop: String?
    for _ in 0..<n {
        let e = evs.randomElement(using: &g)!; kinds.append(e)
        var note = e.rawValue
        let x = m.model
        switch e {
        case .pause: x.startPause()
        case .resume: x.stopPause()
        case .topup: x.startTopUp()
        case .stopTopup: x.stopTopUp()
        case .slider:
            let v = [60, 70, 80, 90].randomElement(using: &g)!
            if x.canSetMacOSLimit && (x.controller.macOSLimitLiftedFrom != nil || !m.prefs.failWrites && !m.mac.helperDown) { want = v }
            x.setLimit(v); x.tick(); note += "\(v)"
        case .sysset:
            let v = [80, 85, 90, 95].randomElement(using: &g)!
            // Exactly the number a pause holds at that moment can't be told from Plateau's own.
            if x.controller.macOSLimitLiftedFrom == nil || m.prefs.values.limit != v { want = v }
            m.prefs.values = MCLValues(featureState: 1, limit: v); m.prefs.notifyChanged(); note += "\(v)"
        case .unplug: m.mac.cablePluggedIn = false
        case .plug: m.mac.cablePluggedIn = true
        case .hot: x.settings.heatProtectionEnabled = true; x.settings.maxTemperatureC = 35; m.mac.temperatureC = 37
        case .cool: m.mac.temperatureC = 30
        case .down: m.mac.helperDown = true
        case .up: m.mac.helperDown = false
        case .sleepWake:
            x.systemWillSleep()
            let lifted = x.controller.topUpActive || x.controller.calibration != nil
            if x.controller.pausedAt == nil && !m.mac.helperDown && !m.prefs.failWrites && !x.simulation && !m.mac.batteryUnreadable {
                let asleep = m.prefs.values.limit!
                // A Top up not lifted yet when the Mac falls asleep is lifted at wake; at a pause's limit it never may be left.
                if asleep != want && !(lifted && asleep == 100) { loop = loop ?? "asleep with \(asleep) not \(want)" }
            }
            m.mac.now += 1800; x.systemDidWake()
        case .crash: m.relaunch()
        case .quit: x.shutdown(); if !m.mac.helperDown && !m.prefs.failWrites && m.prefs.values.limit != want { loop = loop ?? "quit with \(m.prefs.values.limit!) not \(want)" }
            m.relaunch()
        case .simOn: x.simulation = true
        case .simOff: x.simulation = false
        case .discharge: x.startDischarge(to: max(12, m.mac.level.percent! - 5))
        case .stopDischarge: x.stopDischarge()
        case .failOn: m.prefs.failWrites = true
        case .failOff: m.prefs.failWrites = false
        case .blind: m.mac.batteryUnreadable = true
        case .sighted: m.mac.batteryUnreadable = false
        case .calib: x.startCalibration()
        case .stopCalib: x.stopCalibration()
        case .lost: m.gate.losesReply = { $0.command == .setMacOSLimit }
        case .wait: break
        case .slow: m.mac.replyDelay = 1
        case .fast: m.mac.replyDelay = 0
        case .clockBack: m.mac.now -= 3 * 3600
        case .clockOn: m.mac.now += 3 * 3600
        case .macUnreadable: m.gate.pmsetFails = true
        case .macReadable: m.gate.pmsetFails = false
        }
        m.physics()
        let w = [5.0, 20, 60, 200, 400].randomElement(using: &g)!
        let before = m.prefs.writes.count
        m.charge(w) {
            // Here macOS always follows its preferences, so a pause is never "not held".
            if let said = m.model.lastActionMessage, said.contains("didn't hold") { loop = loop ?? "false message: \(said)" }
            let trouble = m.mac.helperDown || m.prefs.failWrites || m.mac.batteryUnreadable || m.gate.losesReply != nil || m.model.simulation
            hotCharging = m.mac.charging && m.mac.temperatureC == 37 && m.model.settings.heatProtectionEnabled && !trouble
                && (m.mac.level.percent ?? 0) >= 50 && (m.mac.level.percent ?? 0) < want - 1 ? hotCharging + 5 : 0
            if hotCharging > 1000 { loop = loop ?? "too warm and charging for \(Int(hotCharging)) s" }
        }
        m.gate.losesReply = nil
        if m.prefs.writes.count - before > 4 { loop = loop ?? "\(m.prefs.writes.count - before) writes in \(w) s" }
        let pt = m.model.pauseTitle.hasPrefix("Charging paused at"), st = m.model.isEnforced && ["Charging paused", "Too warm, paused"].contains(m.model.statusTitle)
        if (pt || st) && m.mac.charging && !m.mac.batteryUnreadable && !m.model.simulation { loop = loop ?? "TEXT says paused while charging: '\(m.model.pauseTitle)' '\(m.model.statusTitle)'" }
        if m.mac.chargerOff, let to = m.model.controller.macOSLimitLiftedTo, to < m.model.controller.macOSLimitLiftedFrom ?? 0, m.model.requested.mode == .heatPaused { loop = loop ?? "BOTH charger off and limit held" }
        hist.append(m.prefs.values.limit ?? -1)
        log += " | \(note) +\(Int(w))s [mac \(m.prefs.values.limit ?? -1) rep \(m.prefs.reported ?? -1) pct \(m.mac.level.percent!) from \(m.model.controller.macOSLimitLiftedFrom ?? -1) inF \(m.model.limitInForce)]"
        // while running normally: limitInForce is the user's whenever Plateau holds a temporary limit.
        if !m.model.simulation, m.model.canSetMacOSLimit, let f = m.model.controller.macOSLimitLiftedFrom, f != want, e != .sysset, m.prefs.values.limit != want { loop = loop ?? "records \(f), user's is \(want)" }
    }
    m.mac.replyDelay = 0; m.mac.helperDown = false; m.prefs.failWrites = false; m.mac.batteryUnreadable = false; m.mac.cablePluggedIn = true; m.mac.temperatureC = 30; m.gate.pmsetFails = false
    if m.model.simulation {
        m.charge(120)
        if m.prefs.values.limit != want { loop = loop ?? "simulating with \(m.prefs.values.limit!) not \(want)" }
        m.model.simulation = false
    }
    m.charge(10)
    m.model.stopDischarge(); m.model.stopTopUp(); m.model.stopCalibration(); m.model.stopPause()
    let w0 = m.prefs.writes.count
    m.charge(900)
    let x = m.model
    var bad = loop
    if m.prefs.values.limit != want || x.limitInForce != want || x.controller.macOSLimitLiftedFrom != nil || m.mac.chargerOff || x.controller.pausedAt != nil {
        bad = "END macOS \(m.prefs.values.limit ?? -1) inForce \(x.limitInForce) from \(x.controller.macOSLimitLiftedFrom ?? -1) chargerOff \(m.mac.chargerOff) paused \(x.controller.pausedAt ?? -1), user's \(want); " + (loop ?? "")
    }
    if m.prefs.writes.count - w0 > 3 { bad = (bad ?? "") + " \(m.prefs.writes.count - w0) writes while quiet" }
    return (log, kinds, bad)
}

/// Random sequences of what a person, macOS, the cable and the helper can do, from fixed seeds: whatever
/// happens, the limit macOS ends with is the one the person chose last, and nothing stays switched off.
@Suite("Pause and heat: random sequences")
@MainActor
struct PauseRandomSequenceTests {
    private func sweep(_ evs: [Ev], seeds: Int, base: UInt64) {
        for i in 0..<seeds {
            let r = fuzz(base + UInt64(i), evs, n: 2 + i % 6)
            if let bad = r.bad { Issue.record("\(bad)\n    \(r.log)") }
        }
    }
    static let scale = Int(ProcessInfo.processInfo.environment["PLATEAU_SEQUENCES"] ?? "") ?? 1
    @Test func aPersonAndTheCable() { sweep([.pause, .resume, .topup, .stopTopup, .unplug, .plug, .hot, .cool, .wait, .crash, .quit, .sleepWake], seeds: 40 * Self.scale, base: 1000) }
    @Test func theSlider() { sweep([.pause, .resume, .slider, .slider, .topup, .stopTopup, .hot, .cool, .wait], seeds: 30 * Self.scale, base: 20000) }
    @Test func systemSettings() { sweep([.pause, .resume, .sysset, .hot, .cool, .wait, .topup, .stopTopup], seeds: 30 * Self.scale, base: 30000) }
    @Test func aFailingHelper() { sweep([.pause, .resume, .topup, .stopTopup, .hot, .cool, .down, .up, .failOn, .failOff, .crash, .quit, .sleepWake, .unplug, .plug], seeds: 40 * Self.scale, base: 40000) }
    @Test func lostReplies() { sweep([.pause, .resume, .hot, .cool, .lost, .wait, .unplug, .plug], seeds: 20 * Self.scale, base: 60000) }
    @Test func aSlowHelper() { sweep([.pause, .resume, .hot, .cool, .slow, .fast, .topup, .stopTopup, .slider, .wait, .crash, .unplug, .plug, .down, .up], seeds: 40 * Self.scale, base: 70000) }
    @Test func everything() { sweep(Ev.allCases.filter { ![.lost, .sysset, .quit].contains($0) }, seeds: 60 * Self.scale, base: 80000) }
    @Test func theClockAndUnreadableReports() { sweep([.pause, .resume, .topup, .stopTopup, .hot, .cool, .clockBack, .clockOn, .macUnreadable, .macReadable, .wait, .wait, .failOn, .failOff, .sleepWake, .simOn, .simOff, .slider], seeds: 40 * Self.scale, base: 90000) }
    @Test func otherModes() { sweep([.pause, .resume, .simOn, .simOff, .discharge, .stopDischarge, .calib, .stopCalib, .blind, .sighted, .hot, .cool, .topup, .stopTopup], seeds: 40 * Self.scale, base: 50000) }
}
