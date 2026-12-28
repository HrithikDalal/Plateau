import Foundation
import Testing

private let stampNow = "Mac16,7 macOS 26C62"
/// 22 Dec 2026, 12:00 UTC.
private let dec22 = Date(timeIntervalSince1970: 1_797_940_800)

private func state(_ f: SetupFeature, _ result: CheckResultKind? = nil, detail: String? = nil, stamp: String = stampNow,
                   switchedOff: Bool = false, consented: Bool = true, at: Date = dec22) -> SetupFeatureState {
    SetupFeatureState(feature: f, consented: consented, record: result.map {
        CheckRecord(feature: f, result: $0, detail: detail, stamp: stamp, checkVersion: f.checkVersion,
                    helperSource: "test", finishedAt: at, switchedOffByYou: switchedOff)
    })
}

@Suite("Setup screens: words")
struct SetupScreenTests {
    @Test func dec22IsTheTwentySecond() {
        #expect(SetupRow.shortDate(dec22) == "22 Dec")
    }

    /// The usual time from the start, the minutes as they pass, and no "3 of 5" that runs past its end.
    @Test func aRunningCheckSaysHowLongItTakes() {
        func at(_ f: SetupFeature, _ minutes: Double) -> String { SetupRow.progress(f, startedAt: dec22, now: dec22.addingTimeInterval(minutes * 60)) }
        #expect(at(.macOSChargeLimit, 0.5) == "Usually takes 6 to 8 minutes")
        #expect(at(.macOSChargeLimit, 3.2) == "Usually takes 6 to 8 minutes, 3 so far")
        #expect(at(.macOSChargeLimit, 12) == "Taking longer than usual: 12 minutes so far, at most about 30")
        #expect(at(.adapterControl, 6) == "Taking longer than usual: 6 minutes so far")
        #expect(at(.powerMode, 0) == "Usually takes a few seconds")
        #expect(at(.macOSChargeLimit, -5) == "Usually takes 6 to 8 minutes", "a clock set back")
    }

    @Test func rowWords() {
        func w(_ s: SetupFeatureState, running: RunningCheck? = nil, waiting: String? = nil, now: Date = dec22) -> String {
            SetupRow.words(s, running: running, waiting: waiting, now: now, stamp: stampNow)
        }
        #expect(w(state(.adapterControl, .passed)) == "On, checked 22 Dec")
        #expect(w(state(.adapterControl, .failed, detail: "the charger kept charging")) == "Didn't pass: the charger kept charging")
        #expect(w(state(.adapterControl, .passed, switchedOff: true)) == "Off: you switched it off")
        #expect(w(state(.adapterControl, .passed, stamp: "Mac16,7 macOS 25A1")) == "macOS was updated: checking again")
        let running = RunningCheck(feature: .adapterControl, startedAt: dec22)
        #expect(w(state(.adapterControl), running: running, now: dec22.addingTimeInterval(130)) == "Checking… Usually takes up to 5 minutes, 2 so far")
        #expect(w(state(.adapterControl), waiting: "Waiting: plug in the charger") == "Waiting: plug in the charger")
        #expect(w(state(.macOSChargeLimit, .restoring)) == "Putting your limit back")
        // A pass whose feature the policy doesn't have on (a policy removed by hand) isn't "On".
        #expect(SetupRow.words(state(.powerMode, .passed), running: nil, waiting: nil, now: dec22.addingTimeInterval(3600),
                               stamp: stampNow, on: false) == "Off: check it again to switch it on")
        #expect(w(state(.adapterControl, .stopped, detail: CheckRecord.stoppedByQuitting)) == "Stopped: Plateau quit, so it runs again later")
        #expect(w(state(.adapterControl, .stopped, detail: CheckRecord.stoppedByYou)) == "Stopped: you stopped it")
        // Another feature's check running doesn't change this row.
        #expect(w(state(.powerMode, .passed), running: running) == "On, checked 22 Dec")
    }

    /// A pass that no longer counts (macOS updated, or the check changed) runs again by itself, so its row
    /// says what that check is waiting for, as a refused or stopped row does: "checking again" alone hid
    /// a condition that could keep it from ever starting (macOS's limit above 90%, say).
    @Test func aStalePassSaysWhatItsCheckIsWaitingFor() {
        let limitTooHigh = "Waiting: macOS's limit needs to be 90% or lower"
        let updated = state(.macOSChargeLimit, .passed, stamp: "Mac16,7 macOS 25A1")
        #expect(SetupRow.words(updated, running: nil, waiting: limitTooHigh, now: dec22, stamp: stampNow, on: false) == limitTooHigh)
        #expect(SetupRow.words(updated, running: nil, waiting: nil, now: dec22, stamp: stampNow, on: false)
                == "macOS was updated: checking again")
        let olderCheck = SetupFeatureState(feature: .powerMode, consented: true,
                                           record: CheckRecord(feature: .powerMode, result: .passed, stamp: stampNow, checkVersion: 1,
                                                               helperSource: "test", finishedAt: dec22))
        #expect(SetupRow.words(olderCheck, running: nil, waiting: "Waiting: a battery reading", now: dec22, stamp: stampNow, on: false)
                == "Waiting: a battery reading")
        #expect(SetupRow.words(olderCheck, running: nil, waiting: nil, now: dec22, stamp: stampNow, on: false)
                == "Plateau's check changed: checking again")
    }

    @Test func titlesAndNotices() {
        #expect(SetupRow.title(.adapterControl) == "Charger switch")
        #expect(SetupNotices.passed(.adapterControl) == "Charger switch passed its check on this Mac. On now: Discharge, Calibration and Heat protection.")
        #expect(SetupNotices.failed(.adapterControl) == "Charger switch didn't pass its check on this Mac: see Hardware & Safety")
        #expect(SetupBanner.text(.adapterControl) == "Checking charger switch on this Mac")
    }

    @Test func aNewResultIsNewsAnOldOneIsnt() {
        let before = SetupStatus(features: [state(.adapterControl), state(.powerMode, .passed)])
        let after = SetupStatus(features: [state(.adapterControl, .passed, at: dec22.addingTimeInterval(60)),
                                           state(.powerMode, .passed)])
        #expect(SetupNotices.news(from: before, to: after).map(\.body) == [SetupNotices.passed(.adapterControl)])
        let failed = SetupStatus(features: [state(.adapterControl, .failed, detail: "x", at: dec22.addingTimeInterval(60))])
        #expect(SetupNotices.news(from: before, to: failed).map(\.body) == [SetupNotices.failed(.adapterControl)])
        #expect(SetupNotices.news(from: nil, to: after).isEmpty, "the first status at launch is the baseline")
        #expect(SetupNotices.news(from: after, to: after).isEmpty)
        // A refusal or a stop isn't news.
        let refused = SetupStatus(features: [state(.adapterControl, .refused, detail: "plug in the charger first")])
        #expect(SetupNotices.news(from: before, to: refused).isEmpty)
    }
}

@Suite("Setup screens: the app's rows")
@MainActor
struct SetupRowAppTests {
    /// While Plateau holds the charger off for a discharge, this Mac reads "unplugged" (and macOS's limit
    /// is taken from its last report on the charger). A row waiting on the charger mustn't ask the
    /// person to plug in a charger that is plugged in.
    @Test func aRowDoesntAskToPlugInWhilePlateauHoldsTheChargerOff() async {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true), macOSLimit: prefs)
        mac.level.percent = 90
        let model = mac.launch(limit: prefs, running: 20)
        #expect(model.startDischarge(to: 60) == nil)
        mac.run(90, model: model)
        #expect(model.chargerHeldOff && model.snapshot?.isPluggedIn == false, "this Mac reads unplugged with the charger held off")
        #expect(model.systemLimit?.effectiveLimit == 80)
        #expect(model.setupWaiting(for: .macOSChargeLimit) == "Waiting: the battery needs to be between 77% and 85%")
        // Unplugged for real: it says so.
        model.stopDischarge()
        mac.cablePluggedIn = false
        mac.run(20, model: model)
        #expect(model.setupWaiting(for: .macOSChargeLimit) == "Waiting: plug in the charger")
    }
}

@Suite("Setup screens: the app posts the news")
@MainActor
struct SetupNoticeAppTests {
    @Test func aPassArrivingWithThePollIsPosted() async {
        let mac = FakeMac(); let port = FakeNotificationPort()
        var hooks = mac.hooks
        hooks.notifier = port
        mac.setupStatus = SetupStatus(features: [state(.adapterControl)])
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(40, model: model)
        await drainMain()
        #expect(port.posted.isEmpty)
        mac.setupStatus = SetupStatus(features: [state(.adapterControl, .passed, at: mac.now)])
        model.refreshHelper(force: true)
        await drainMain()
        #expect(port.posted.map(\.body) == [SetupNotices.passed(.adapterControl)])
        #expect(port.posted.first?.kind == .featureChecks)
    }
}
