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

    typealias Need = MacOSUpdateNotice.Need
    static let off = "Until it passes, Top up, Pause charging and setting the limit from Plateau are off."

    /// As on the owner's Mac on 2026-12-28: everything passed again but the limit, and macOS's limit is off.
    @Test func withMacOSsLimitOffItAsksForTheOneStep() {
        let m = model(onlyTheLimitWaits(state(.macOSChargeLimit, .passed, stamp: before)), limit: nil)
        #expect(m.checksPendingAfterMacOSUpdate == [.macOSChargeLimit])
        let n = m.macOSUpdateNotice
        #expect(n?.title == "macOS was updated: set Charge Limit")
        #expect(n?.message == "In Battery Settings, click the info button next to Charging and set Charge Limit to 90% or lower. Plateau then checks that it can still change it.")
        #expect(n?.needsChargeLimit == true && m.updateNoticeAsksForChargeLimit)
        #expect(n?.needs.prefix(3) == [Need(text: "Charger connected", met: true, now: "now connected"), Need(text: "Charge Limit at 90% or lower", met: false, now: "now off"),
                                       Need(text: "Battery close to that limit", met: false, now: "now 97%")])
        #expect(n?.timing == "Starts by itself 2 to 3 minutes after everything is ready, then usually takes 6 to 8 minutes. " + Self.off)
    }

    /// A limit over 90% can't be raised by 10, and without the charger no check runs: both are the
    /// person's to do.
    @Test func aLimitTooHighOrNoChargerIsAStepToo() {
        let limit = onlyTheLimitWaits(state(.macOSChargeLimit, .passed, stamp: before))
        let high = model(limit, limit: 95).macOSUpdateNotice
        #expect(high?.needsChargeLimit == true)
        #expect(high?.needs[1] == Need(text: "Charge Limit at 90% or lower", met: false, now: "now 95%"))
        let unplugged = model(limit, limit: 90, pluggedIn: false).macOSUpdateNotice
        #expect(unplugged?.title == "macOS was updated: plug in the charger")
        #expect(unplugged?.needs.first == Need(text: "Charger connected", met: false, now: "now unplugged"))
    }

    @Test func withALimitItSaysWhatTheCheckWaitsFor() {
        let n = model(onlyTheLimitWaits(state(.macOSChargeLimit, .passed, stamp: before)), limit: 90).macOSUpdateNotice
        #expect(n?.title == MacOSUpdateNotice.waitingTitle && n?.needsChargeLimit == false)
        #expect(n?.message == "Nothing to do: keep the charger connected while macOS brings the battery down to your limit.")
        #expect(n?.needs[2] == Need(text: "Battery between 87% and 95%", met: false, now: "now 97%"))
        func at(_ percent: Double) -> String? {
            MacOSUpdateNotice.of(pending: [.macOSChargeLimit], battery: SimulatedBattery(charge: percent, pluggedIn: true, temperatureC: 27).snapshot(at: Date()),
                                 limit: SystemChargeLimit(.limits([.init(soc: 90, reason: "manualChargeLimit", terminated: false)])), busy: false)?.message
        }
        #expect(at(60) == "Nothing to do: keep the charger connected while the battery charges up to your limit.")
    }

    /// The list says "ready" exactly when the scheduler would start the check, whatever the battery,
    /// charger and limit: a list all ticked with a check that never starts would be worse than none.
    @Test func theListAgreesWithTheScheduler() {
        for pluggedIn in [true, false] {
            for percent in stride(from: 20, through: 100, by: 1) {
                for mA in [-2000, 0, 99, 100, 3000] {
                    var b = SimulatedBattery(charge: Double(percent), pluggedIn: pluggedIn, temperatureC: 27).snapshot(at: Date())
                    b.percent = percent
                    b.amperageMA = mA
                    for limit in [nil, 50, 75, 80, 90, 91, 100] as [Int?] {
                        let l = limit.map { SystemChargeLimit(.limits([.init(soc: $0, reason: "manualChargeLimit", terminated: false)])) } ?? SystemChargeLimit(.none)
                        for f in [SetupFeature.macOSChargeLimit, .adapterControl] {
                            let ready = MacOSUpdateNotice.needs([f], battery: b, limit: l, busy: false).allSatisfy(\.met)
                            #expect(ready == (SetupScheduler.wait(for: f, battery: b, macOSLimit: l) == nil), "\(f) \(percent)% \(mA) mA limit \(limit ?? 0) \(pluggedIn)")
                        }
                    }
                }
            }
        }
    }

    /// The banner for the running check takes its place, on the dashboard too.
    @Test func aRunningCheckTakesItsPlace() {
        let m = model(onlyTheLimitWaits(state(.macOSChargeLimit, .passed, stamp: before)), limit: 90)
        m.setup?.running = RunningCheck(feature: .macOSChargeLimit, startedAt: Date())
        #expect(m.macOSUpdateNotice == nil)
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

    /// As on the owner's Mac on 2026-12-28 at 13:44: the check ran on the new build and ended while putting
    /// the limit back, then as failed. Plateau doesn't repeat it by itself, so the notice stays, with a button.
    @Test func aCheckThatDidntPassKeepsTheNoticeWithAButton() {
        func launch(_ result: CheckResultKind, verifiedOn: String?) -> (FakeMac, AppModel) {
            var policy = WritePolicy(adapterControl: true, verifiedOn: ["adapterControl": here])
            policy.verifiedOn["macOSChargeLimit"] = verifiedOn
            let mac = FakeMac(policy: policy)
            mac.installed = true
            mac.level.percent = 84
            mac.setupStatus = SetupStatus(features: onlyTheLimitWaits(state(.macOSChargeLimit, result, detail: "x")))
            let m = mac.launch { $0.readSystemLimit = { SystemChargeLimit(.limits([.init(soc: 80, reason: "manualChargeLimit", terminated: false)])) } }
            mac.run(20, model: m)
            return (mac, m)
        }
        let (a, restoring) = launch(.restoring, verifiedOn: before)
        #expect(restoring.macOSUpdateNotice == .restoring)
        let (b, failed) = launch(.failed, verifiedOn: before)
        #expect(failed.macOSUpdateNotice?.title == "macOS was updated: check didn't pass")
        #expect(failed.macOSUpdateNotice?.action == .checkAgain(.macOSChargeLimit))
        #expect(failed.macOSUpdateNotice?.timing == "You can run it once an hour. It usually takes 6 to 8 minutes. " + Self.off)
        #expect(failed.macOSUpdateNotice?.needs[2] == Need(text: "Battery between 77% and 85%", met: true, now: "now 84%"))
        let (d, cutShort) = launch(.stopped, verifiedOn: before)
        #expect(cutShort.macOSUpdateNotice?.timing.hasPrefix("The last try was cut short, so it starts again by itself") == true)
        let (c, first) = launch(.failed, verifiedOn: nil)
        #expect(first.macOSUpdateNotice == nil, "a failure in a first setup isn't the update's doing")
        withExtendedLifetime((a, b, c, d)) {}
    }

    /// Settings moved from another Mac carry its stamp: that's no macOS update.
    @Test func anotherMacIsNoUpdate() {
        #expect(MachineIdentity.isOtherBuild("Mac16,7 macOS 26C62", of: "Mac16,7 macOS 26C91"))
        #expect(!MachineIdentity.isOtherBuild("Mac15,3 macOS 26C62", of: "Mac16,7 macOS 26C91"))
        #expect(!MachineIdentity.isOtherBuild("Mac16,7 macOS 26C91", of: "Mac16,7 macOS 26C91"))
        #expect(!MachineIdentity.isOtherBuild("", of: "Mac16,7 macOS 26C91"))
    }

    @Test func itsWordsFollowWhatIsLeft() {
        func notice(_ p: [SetupFeature], busy: Bool = false) -> MacOSUpdateNotice? {
            MacOSUpdateNotice.of(pending: p, battery: SimulatedBattery(charge: 90, pluggedIn: true, temperatureC: 27).snapshot(at: Date()),
                                 limit: SystemChargeLimit(.none), busy: busy)
        }
        #expect(notice([]) == nil)
        #expect(notice(SetupFeature.allCases)?.message.hasPrefix("In Battery Settings") == true)
        #expect(notice(SetupFeature.allCases)?.timing.hasSuffix("then usually takes about 15 minutes in all. Until the checks pass, some features are off.") == true)
        let quick = notice([.powerMetrics])
        #expect(quick?.message == "Plateau checks that its features still work on this version. There's nothing to do.")
        #expect(quick?.needs == [] && quick?.timing == "Starts by itself within 2 to 3 minutes, then usually takes a few seconds. Until it passes, power by component is off.")
        #expect(notice([.adapterControl])?.needs.map(\.text) == ["Charger connected", "Battery at 30% or more"])
        #expect(notice([.adapterControl], busy: true)?.needs.last == Need(text: "No discharge, Top up, pause or calibration running", met: false))
    }
}
