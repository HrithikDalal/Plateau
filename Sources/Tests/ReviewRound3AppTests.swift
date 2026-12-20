import Foundation
import Testing

/// Round 3 review fixes on the app side.
@Suite("Review round 3: app")
@MainActor
struct ReviewRound3AppTests {
    func launch(_ mac: FakeMac, others: OtherBatteryApps = .none, prefs: FakeMacOSLimit? = nil) -> AppModel {
        var hooks = mac.hooks
        hooks.scanOtherApps = { others }
        if let prefs { hooks.readSystemLimit = { prefs.limitReading } }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return model
    }

    /// Architect r3 minor 3: a discharge isn't queued behind the other app, to start by itself when it quits.
    @Test func aDischargeIsRefusedWhileOtherAppRunsAndSaysWhy() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = launch(mac, others: OtherBatteryApps(otherAppRunning: true))
        mac.run(10, model: model)
        #expect(model.startDischarge(to: 50)?.contains("Quit the other app") == true)
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(model.dischargeBlocker?.short == "the other app is running")
    }

    /// UX r3 R3-2: no "Plateau keeps asking" under "Plateau changes nothing while it runs".
    @Test func noKeepsAskingNoticeWhileOtherAppRuns() {
        let mac = FakeMac()
        mac.level.percent = 90
        var others = OtherBatteryApps.none
        var hooks = mac.hooks
        hooks.scanOtherApps = { others }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        others = OtherBatteryApps(otherAppRunning: true)
        mac.run(40, model: model)
        #expect(!model.notices.contains { $0.contains("keeps asking") })
    }

    /// UX r3 R3-5: a saved Automatic discharge with no helper isn't a running discharge.
    @Test func noStopDischargeWhereNoDischargeCanRun() {
        let mac = FakeMac()
        mac.installed = false
        mac.level.percent = 95
        let model = launch(mac)
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(!model.automaticDischargeRunning)
        #expect(!model.quickItems.contains { $0.action == .stopDischarge })
    }

    /// UX r3 R3-4: the question names the limit that will be set.
    @Test func aLinkBelowMacOSsRangeNamesTheLimitThatWillBeSet() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let model = launch(mac, prefs: prefs)
        mac.run(10, model: model)
        #expect(model.canSetMacOSLimit)
        var asked: String?
        model.confirmLink = { asked = $0; return true }
        model.handle(url: try #require(URL(string: "plateau://limit/70")))
        #expect(asked?.hasPrefix("Set the charge limit to 80% (asked for 70%") == true, "\(asked ?? "nil")")
        #expect(AppModel.linkDescription(["limit", "70"]) == "Set the charge limit to 70%", "Plateau's own limit takes 70")
    }
}

/// UX r3 R3-3: pressing a button twice for the same refusal still answers.
@Suite("A repeated answer renews")
@MainActor
struct RepeatedAnswerTests {
    @Test func theSameRefusalTwiceRenewsItsTimeAndCounts() {
        let mac = FakeMac()
        mac.cablePluggedIn = false
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.toggleTopUp()
        let first = model.lastActionMessageAt
        #expect(model.lastActionMessage?.hasPrefix("Top up didn't start") == true)
        mac.run(60, model: model)
        model.toggleTopUp()
        #expect(model.actionMessageRepeats == 1)
        #expect((model.lastActionMessageAt ?? .distantPast) > (first ?? .distantFuture), "the five minutes start again")
    }

    @Test func aMessageFromReadingsIsntCountedAsARepeat() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.lastActionMessage = "x"
        model.lastActionMessage = "x"
        #expect(model.actionMessageRepeats == 0)
    }
}

/// UX r2 R2-1: a scheduled Low Power task is logged when the helper answers, not before.
@Suite("Schedule: Low Power waits for the helper")
@MainActor
struct ScheduleLowPowerOutcomeTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        return model
    }

    @Test func itSaysSentThenDone() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, lowPowerMode: true))
        let model = start(mac)
        mac.replyDelay = 2
        var final: String?
        #expect(model.perform(.lowPowerMode(true)) { final = $0 } == AppModel.sentToHelperOutcome)
        #expect(final == nil, "not settled before the helper answers")
        mac.run(5, model: model)
        #expect(final == "Done")
        #expect(mac.pmsetCalls.count == 1)
    }

    @Test func aHelperThatDoesntAnswerIsLoggedAsFailed() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, lowPowerMode: true))
        let model = start(mac)
        mac.replyDelay = 30                                  // past the client's timeout
        var final: String?
        _ = model.perform(.lowPowerMode(true)) { final = $0 }
        mac.run(15, model: model)
        #expect(final == "Failed: Low Power Mode wasn't changed: the helper didn't answer")
    }
}
