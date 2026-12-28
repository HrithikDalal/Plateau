import Foundation
import Testing

private let here = MachineIdentity.current.stamp
private let before = here.components(separatedBy: " macOS ")[0] + " macOS 1A1"

private func state(_ f: SetupFeature, _ result: CheckResultKind?, stamp: String = here, detail: String? = nil,
                   switchedOff: Bool = false, consented: Bool = true) -> SetupFeatureState {
    SetupFeatureState(feature: f, consented: consented, record: result.map {
        CheckRecord(feature: f, result: $0, detail: detail, stamp: stamp, checkVersion: f.checkVersion, helperSource: "test",
                    finishedAt: Date(timeIntervalSince1970: 1_800_000_000), switchedOffByYou: switchedOff)
    })
}

@Suite("After a macOS update: the notice at the top")
@MainActor
struct MacOSUpdateNoticeTests {
    /// The renderer's pretend Mac: a helper that answers, and macOS's limit as given.
    private func model(_ features: [SetupFeatureState], limit: Int?, pluggedIn: Bool = true) -> AppModel {
        let model = AppModel(launchMode: .simulationOnly, persist: false)
        model.previewProbe = HardwareProbe(smcAvailable: true, adapterControl: .chie)
        model.previewMacOSLimit = limit
        model.sim = SimulatedBattery(charge: 97, pluggedIn: pluggedIn, temperatureC: 27)
        model.setup = SetupStatus(features: features)
        model.tick(advanceSimulation: false)
        return model
    }
    private func onlyTheLimitWaits(_ limit: SetupFeatureState) -> [SetupFeatureState] {
        [state(.powerMetrics, .passed), state(.powerMode, .passed), state(.adapterControl, .passed), limit]
    }

    static let setLimit = "In Battery Settings, click the info button next to Charging and set Charge Limit to 90% or lower. Keep the charger connected. Plateau then checks it and switches your limit, Top up and Pause charging back on."

    /// A limit over 90% can't be raised by 10, and without the charger no check runs: both are the
    /// person's to do, never "by itself".
    @Test func aLimitTooHighOrNoChargerIsAStepToo() {
        let limit = onlyTheLimitWaits(state(.macOSChargeLimit, .passed, stamp: before))
        #expect(model(limit, limit: 95).macOSUpdateNotice?.message == Self.setLimit)
        #expect(model(limit, limit: 95).updateNoticeAsksForChargeLimit)
        let unplugged = model(limit, limit: 90, pluggedIn: false).macOSUpdateNotice
        #expect(unplugged == MacOSUpdateNotice(title: MacOSUpdateNotice.stepTitle, message: "Plug in the charger. Plateau then checks by itself and switches your limit, Top up and Pause charging back on."))
    }

    /// As on the owner's Mac on 2026-12-28: everything passed again but the limit, and macOS's limit is off.
    @Test func withMacOSsLimitOffItAsksForTheOneStep() {
        let m = model(onlyTheLimitWaits(state(.macOSChargeLimit, .passed, stamp: before)), limit: nil)
        #expect(m.checksPendingAfterMacOSUpdate == [.macOSChargeLimit])
        #expect(m.macOSUpdateNotice?.needsChargeLimit == true)
        #expect(m.macOSUpdateNotice?.title == "macOS was updated: one step needed")
        #expect(m.macOSUpdateNotice?.message == Self.setLimit)
        #expect(m.updateNoticeAsksForChargeLimit)
    }

    @Test func withALimitItSaysWhatTheCheckWaitsFor() {
        let m = model(onlyTheLimitWaits(state(.macOSChargeLimit, .passed, stamp: before)), limit: 90)
        #expect(m.macOSUpdateNotice?.needsChargeLimit == false)
        #expect(m.macOSUpdateNotice?.message == "Plateau checks by itself once the battery is between 87% and 95%. Until then, you can't set the limit from Plateau, and Top up and Pause charging are off.")
    }

    @Test func itGoesOnceEveryCheckHasPassedHere() {
        #expect(model(SetupFeature.allCases.map { state($0, .passed) }, limit: 80).macOSUpdateNotice == nil)
    }

    /// A first setup, a failure, and what the person switched off or stopped aren't the update's doing.
    @Test func onlyAnEarlierPassCounts() {
        for s in [state(.macOSChargeLimit, nil), state(.macOSChargeLimit, .failed, stamp: before),
                  state(.macOSChargeLimit, .passed, stamp: before, switchedOff: true),
                  state(.macOSChargeLimit, .stopped, detail: CheckRecord.stoppedByYou),
                  state(.macOSChargeLimit, .refused), state(.macOSChargeLimit, .passed, stamp: before, consented: false)] {
            #expect(model(onlyTheLimitWaits(s), limit: nil).macOSUpdateNotice == nil)
        }
    }

    /// A check refused or cut short on the new build replaces the earlier pass in its record: the helper's
    /// policy still names the build it passed on, so the notice stays. In normal mode, with a helper.
    @Test func aRefusedCheckKeepsTheNotice() {
        var policy = WritePolicy(adapterControl: true, verifiedOn: ["adapterControl": here, "macOSChargeLimit": before])
        func launch() -> (FakeMac, AppModel) {
            let mac = FakeMac(policy: policy)
            mac.installed = true
            mac.level.percent = 97
            mac.setupStatus = SetupStatus(features: onlyTheLimitWaits(state(.macOSChargeLimit, .refused, detail: "unplugged")))
            let m = mac.launch { $0.readSystemLimit = { SystemChargeLimit(.none) } }
            mac.run(20, model: m)
            return (mac, m)
        }
        let (mac, updated) = launch()
        #expect(updated.macOSUpdateNotice?.needsChargeLimit == true)
        #expect(updated.canUse(.discharge), "so no Monitoring only banner would show")
        policy.verifiedOn["macOSChargeLimit"] = nil
        let (mac2, neverPassed) = launch()
        #expect(neverPassed.macOSUpdateNotice == nil, "a first setup isn't an update")
        withExtendedLifetime((mac, mac2)) {}
    }

    /// Settings moved from another Mac carry its stamp: that's no macOS update.
    @Test func anotherMacIsNoUpdate() {
        #expect(AppModel.isOtherBuild("Mac16,7 macOS 26C62", of: "Mac16,7 macOS 26C91"))
        #expect(!AppModel.isOtherBuild("Mac15,3 macOS 26C62", of: "Mac16,7 macOS 26C91"))
        #expect(!AppModel.isOtherBuild("Mac16,7 macOS 26C91", of: "Mac16,7 macOS 26C91"))
        #expect(!AppModel.isOtherBuild("", of: "Mac16,7 macOS 26C91"))
    }

    @Test func itsWordsFollowWhatIsLeft() {
        func notice(_ p: [SetupFeature], running: Bool = false, _ w: @escaping (SetupFeature) -> SetupScheduler.Wait? = { _ in nil }) -> MacOSUpdateNotice? {
            MacOSUpdateNotice.of(pending: p, running: running, wait: w)
        }
        #expect(notice([]) == nil)
        #expect(notice(SetupFeature.allCases)?.message == "Plateau checks by itself, so there's nothing you need to do. Until it has, some features are off.")
        #expect(notice([.powerMetrics])?.message.hasSuffix("Until it has, power by component is off.") == true)
        #expect(notice([.adapterControl]) { _ in .batteryAtLeast(30) }?.message
                == "Plateau checks by itself once the battery is at 30% or more. Until then, Discharge, Calibration and Heat protection are off.")
        #expect(notice([.macOSChargeLimit]) { _ in .chargingToStop }?.message.hasPrefix("Plateau checks by itself once the battery stops charging.") == true)
        #expect(notice([.macOSChargeLimit]) { _ in .limitReading }?.title == MacOSUpdateNotice.waitingTitle)
        #expect(notice([.macOSChargeLimit], running: true) { _ in .noLimitSet }?.title == "macOS was updated: checking now")
        #expect(notice([.powerMode, .macOSChargeLimit]) { $0 == .macOSChargeLimit ? .noLimitSet : nil }?.needsChargeLimit == true,
                "the person's step comes first")
    }
}
