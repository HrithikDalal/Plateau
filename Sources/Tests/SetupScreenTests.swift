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

    @Test func rowWords() {
        func w(_ s: SetupFeatureState, running: RunningCheck? = nil, waiting: String? = nil, now: Date = dec22) -> String {
            SetupRow.words(s, running: running, waiting: waiting, now: now, stamp: stampNow)
        }
        #expect(w(state(.adapterControl, .passed)) == "On, checked 22 Dec")
        #expect(w(state(.adapterControl, .failed, detail: "the charger kept charging")) == "Didn't pass: the charger kept charging")
        #expect(w(state(.adapterControl, .passed, switchedOff: true)) == "Off: you switched it off")
        #expect(w(state(.adapterControl, .passed, stamp: "Mac16,7 macOS 25A1")) == "macOS was updated: checking again")
        let running = RunningCheck(feature: .adapterControl, startedAt: dec22)
        #expect(w(state(.adapterControl), running: running, now: dec22.addingTimeInterval(130)) == "Checking… 2 of 5 minutes")
        #expect(w(state(.adapterControl), waiting: "Waiting: plug in the charger") == "Waiting: plug in the charger")
        #expect(w(state(.macOSChargeLimit, .restoring)) == "Putting your limit back")
        // Final review: a pass whose feature the policy doesn't have on (an LED answer that never came, a
        // policy removed by hand) isn't "On".
        #expect(SetupRow.words(state(.magsafeLED, .passed), running: nil, waiting: nil, now: dec22.addingTimeInterval(3600),
                               stamp: stampNow, on: false) == "Off: check it again to switch it on")
        // Another feature's check running doesn't change this row.
        #expect(w(state(.powerMode, .passed), running: running) == "On, checked 22 Dec")
    }

    @Test func titlesAndNotices() {
        #expect(SetupRow.title(.adapterControl) == "Charger control")
        #expect(SetupNotices.passed(.adapterControl) == "Charger control is on: it passed its check on this Mac")
        #expect(SetupNotices.failed(.adapterControl) == "Charger control didn't pass its check: see Hardware & Safety")
        #expect(SetupNotices.passed(.magsafeLED) == "\(SetupRow.title(.magsafeLED)) is on: it passed its check on this Mac")
        #expect(SetupBanner.text(.adapterControl) == "Checking charger control on this Mac")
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
        // The LED's pass is news only once the person has answered (the policy switches it on then).
        let led = SetupStatus(features: [state(.magsafeLED, .passed)])
        #expect(SetupNotices.news(from: SetupStatus(features: [state(.magsafeLED)]), to: led).isEmpty)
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
