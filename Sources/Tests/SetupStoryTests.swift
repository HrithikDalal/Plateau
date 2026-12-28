import Foundation
import Testing

/// On this Mac (no pause key, the charger switch, macOS's own Charge
/// Limit) nothing a setup check can switch on is called impossible. Each feature names the check that
/// switches it on, and each check's "Turns on" list is what a pass of it really switches on.
@Suite("Setup story: what each feature waits for")
@MainActor
struct SetupStoryMatrixTests {
    let thisMac = HardwareProbe(smcAvailable: true, adapterControl: .chie,
                                temperatureKeys: ["TB0T", "TB1T", "TB2T"], systemPowerKey: "PSTR", adapterPowerKey: "PDTR")

    private func row(_ m: [FeatureStatus], _ id: FeatureID) -> FeatureStatus? { m.first { $0.id == id } }

    private func policy(_ on: Set<SetupFeature>) -> WritePolicy {
        WritePolicy(adapterControl: on.contains(.adapterControl), macOSChargeLimit: on.contains(.macOSChargeLimit),
                    powerMetrics: on.contains(.powerMetrics), powerMode: on.contains(.powerMode))
    }

    @Test func topUpAndTheLimitWaitForTheHelperAndTheLimitCheck() {
        // No helper.
        let none = FeatureMatrix.evaluate(probe: thisMac, helperConnected: false, macOSLimit: 80)
        #expect(row(none, .topUp)?.state == .needsHelper)
        #expect(row(none, .chargeLimit)?.state == .byMacOS, "macOS holds 80% without Plateau")
        let noneNoLimit = FeatureMatrix.evaluate(probe: thisMac, helperConnected: false, macOSLimit: nil)
        #expect(row(noneNoLimit, .chargeLimit)?.state == .needsHelper)
        #expect(row(noneNoLimit, .topUp)?.state == .needsHelper)
        // The helper, the check not passed yet.
        let waiting = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true, macOSLimit: 80)
        #expect(row(waiting, .topUp)?.state == .writeDisabled)
        #expect(row(waiting, .chargeLimit)?.state == .byMacOS)
        #expect(row(FeatureMatrix.evaluate(probe: thisMac, helperConnected: true, macOSLimit: nil), .chargeLimit)?.state == .writeDisabled)
        // Passed.
        let on = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true, policy: policy([.macOSChargeLimit]), macOSLimit: 80)
        #expect(row(on, .topUp)?.state == .works && row(on, .chargeLimit)?.state == .works)
    }

    @Test func nothingACheckCanSwitchOnIsCalledImpossible() {
        for helper in [false, true] {
            for on in [Set<SetupFeature>(), Set(SetupFeature.allCases)] {
                for limit in [nil, 80] as [Int?] {
                    let m = FeatureMatrix.evaluate(probe: thisMac, helperConnected: helper, policy: policy(on), macOSLimit: limit)
                    for f in m where f.id.setupCheck != nil {
                        #expect(f.state != .unsupported, "\(f.name) can be switched on by a check here")
                    }
                }
            }
        }
    }

    @Test func topUpSaysItWorksThroughMacOSsLimit() {
        for helper in [false, true] {
            for on in [Set<SetupFeature>(), [.macOSChargeLimit]] {
                let m = FeatureMatrix.evaluate(probe: thisMac, helperConnected: helper, policy: policy(on), macOSLimit: 80)
                #expect(row(m, .topUp)?.detail.contains("macOS's Charge Limit") == true)
            }
        }
    }

    /// The table behind every "Turns on" line and every "Waiting for … check" badge.
    @Test func eachFeatureNamesItsCheck() {
        #expect(SetupFeature.adapterControl.turnsOn == [.heatProtection, .discharge, .calibration])
        #expect(SetupFeature.macOSChargeLimit.turnsOn == [.chargeLimit, .topUp, .pauseCharging, .heatProtection])
        #expect(SetupFeature.powerMode.turnsOn == [.lowPowerMode, .highPowerRules])
        #expect(SetupFeature.powerMetrics.turnsOn == [.powerBreakdown])
        #expect(FeatureID.batteryMonitoring.setupCheck == nil && FeatureID.schedule.setupCheck == nil)
    }

    /// A check's "Turns on" list is exactly what flipping its switch alone makes usable, with the helper
    /// there and nothing else on: no line claims more than the code does.
    @Test func aPassTurnsOnWhatItsRowSays() {
        func usable(_ m: [FeatureStatus], _ id: FeatureID) -> Bool { AppModel.canUse(id, in: m, realCapabilities: true) }
        for limit in [nil, 80] as [Int?] {
            let before = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true, policy: policy([]), macOSLimit: limit)
            for f in SetupFeature.allCases {
                let after = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true, policy: policy([f]), macOSLimit: limit)
                let turnedOn = FeatureID.allCases.filter { !usable(before, $0) && usable(after, $0) }
                #expect(turnedOn == f.turnsOn, "\(f) with macOS's limit \(String(describing: limit))")
            }
        }
    }

    @Test func heatProtectionClaimsTheSwitchWasCheckedOnlyOnceItWas() {
        for helper in [false, true] {
            let before = FeatureMatrix.evaluate(probe: thisMac, helperConnected: helper, policy: policy([]), macOSLimit: 80)
            #expect(row(before, .heatProtection)?.detail.contains("checked on this Mac") == false)
            #expect(row(before, .heatProtection)?.detail.contains("once its check has passed") == true)
        }
        let after = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true, policy: policy([.adapterControl]), macOSLimit: 80)
        #expect(row(after, .heatProtection)?.detail.contains("passed its check on this Mac") == true)
    }

    /// Calibration's words don't only say to turn macOS's limit off, on a page that says to turn it on.
    @Test func calibrationSaysPlateauLiftsTheLimitOnceItsCheckPasses() {
        let before = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true, policy: policy([.adapterControl]), macOSLimit: 80)
        #expect(row(before, .calibration)?.detail.contains("Once the macOS Charge Limit check has passed, Plateau lifts the limit") == true)
        let after = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true, policy: policy([.adapterControl, .macOSChargeLimit]), macOSLimit: 80)
        #expect(row(after, .calibration)?.detail.contains("lifted to 100% for the two charge steps") == true)
    }

    @Test func aMacWithoutTheSwitchCantDischarge() {
        #expect(FeatureState.unsupported.displayTitle == "Not on this Mac")
        let m = FeatureMatrix.evaluate(probe: .none, helperConnected: true)
        #expect(row(m, .discharge)?.state == .unsupported)
    }
}

private let storyStamp = "Mac16,7 macOS 27C62"
private let storyDate = Date(timeIntervalSince1970: 1_797_940_800)

private func checkState(_ f: SetupFeature, _ result: CheckResultKind? = nil, stamp: String = storyStamp,
                        switchedOff: Bool = false, consented: Bool = true, detail: String? = nil) -> SetupFeatureState {
    SetupFeatureState(feature: f, consented: consented, record: result.map {
        CheckRecord(feature: f, result: $0, detail: detail ?? ($0 == .failed ? "the charger didn't switch off" : nil), stamp: stamp,
                    checkVersion: f.checkVersion, helperSource: "test", finishedAt: storyDate, switchedOffByYou: switchedOff)
    })
}

/// The words a feature's badge, tile and refusal use while it waits: which check, and whether it ran.
@Suite("Setup story: badge words")
struct FeatureWaitTests {
    private func wait(_ id: FeatureID, _ state: FeatureState, setup: SetupStatus? = SetupStatus(),
                      policy: WritePolicy = .disabled, limitOff: Bool = false) -> FeatureWait? {
        FeatureWait.of(FeatureStatus(id: id, state: state, detail: "x"), setup: setup, policy: policy,
                       macOSLimitOff: limitOff, stamp: storyStamp)
    }

    @Test func eachStateSaysWhatItWaitsFor() {
        #expect(wait(.discharge, .needsHelper) == .helper)
        #expect(wait(.discharge, .writeDisabled, setup: nil) == .check(.adapterControl), "no status yet: still its check")
        #expect(wait(.discharge, .writeDisabled, setup: SetupStatus(features: [checkState(.adapterControl)])) == .check(.adapterControl))
        #expect(wait(.topUp, .writeDisabled, setup: SetupStatus(features: [checkState(.macOSChargeLimit)])) == .check(.macOSChargeLimit))
        #expect(wait(.discharge, .writeDisabled, setup: SetupStatus(features: [checkState(.adapterControl, consented: false)])) == .updateHelper)
        #expect(wait(.discharge, .writeDisabled, setup: SetupStatus(running: RunningCheck(feature: .adapterControl, startedAt: storyDate),
                                                                     features: [checkState(.adapterControl)])) == .checking(.adapterControl))
        #expect(wait(.calibration, .writeDisabled, setup: SetupStatus(features: [checkState(.adapterControl, .failed)])) == .failed(.adapterControl))
        #expect(wait(.heatProtection, .writeDisabled,
                     setup: SetupStatus(features: [checkState(.adapterControl, .passed, switchedOff: true)])) == .switchedOff(.adapterControl))
        #expect(wait(.highPowerRules, .writeDisabled,
                     setup: SetupStatus(features: [checkState(.powerMode, .passed, stamp: "Mac16,7 macOS 26A1")])) == .check(.powerMode),
                "a pass from before a macOS update runs again by itself")
        #expect(wait(.discharge, .writeDisabled,
                     setup: SetupStatus(features: [checkState(.adapterControl, .passed)])) == .checkAgain(.adapterControl),
                "passed but off: it doesn't run by itself")
        #expect(wait(.discharge, .writeDisabled,
                     setup: SetupStatus(features: [checkState(.adapterControl, .stopped, detail: CheckRecord.stoppedByYou)])) == .checkAgain(.adapterControl))
        #expect(wait(.discharge, .writeDisabled,
                     setup: SetupStatus(features: [checkState(.adapterControl, .stopped)])) == .check(.adapterControl), "runs again later")
        #expect(wait(.discharge, .works) == nil && wait(.batteryMonitoring, .works) == nil)
    }

    @Test func withMacOSsLimitOffTheLimitWaitsForSystemSettingsFirst() {
        #expect(wait(.chargeLimit, .needsHelper, limitOff: true) == .helper, "with it, a limit can be set over none")
        #expect(wait(.topUp, .writeDisabled, limitOff: true) == .chargeLimitOff)
        #expect(wait(.discharge, .needsHelper, limitOff: true) == .helper, "only the limit's features")
        #expect(wait(.chargeLimit, .needsHelper, policy: WritePolicy(macOSChargeLimit: true), limitOff: true) == .helper,
                "its check passed: Plateau can set a limit once the helper is back")
    }

    @Test func badgeWords() {
        #expect(FeatureWait.helper.short(.topUp) == "Needs helper")
        #expect(FeatureWait.check(.adapterControl).short(.discharge) == "Waiting for charger check")
        #expect(FeatureWait.check(.macOSChargeLimit).short(.topUp) == "Waiting for limit check")
        #expect(FeatureWait.check(.powerMode).short(.highPowerRules) == "Waiting for Energy Mode check")
        #expect(FeatureWait.check(.powerMetrics).short(.powerBreakdown) == "Waiting for power check")
        #expect(FeatureWait.checking(.adapterControl).short(.discharge) == "Checking")
        #expect(FeatureWait.failed(.adapterControl).short(.discharge) == "Didn't pass")
        #expect(FeatureWait.switchedOff(.adapterControl).short(.discharge) == "Switched off")
        #expect(FeatureWait.updateHelper.short(.discharge) == "Update helper")
        #expect(FeatureWait.chargeLimitOff.short(.chargeLimit) == "Turn on Charge Limit")
        #expect(FeatureWait.chargeLimitOff.short(.topUp) == "No limit to lift")
        for w in [FeatureWait.helper, .updateHelper, .chargeLimitOff, .check(.adapterControl), .checking(.powerMode),
                  .failed(.macOSChargeLimit), .switchedOff(.powerMetrics), .checkAgain(.adapterControl)] {
            let full = w.full(.topUp)
            #expect(!full.hasSuffix("."), "a sentence callers end themselves: \(full)")
        }
        #expect(FeatureWait.failed(.adapterControl).full(.discharge) == "The charger switch check didn't pass on this Mac")
    }
}

/// The same words as the app shows them, from a helper's setup status.
@Suite("Setup story: the app's badges and refusals")
@MainActor
final class SetupStoryAppTests {
    private var macs: [FakeMac] = []

    private func start(installed: Bool = true, policy: WritePolicy = WritePolicy(adapterControl: true),
                       setup: SetupStatus? = SetupStatus(features: SetupFeature.allCases.map { checkState($0) }),
                       limit: SystemChargeLimit? = SystemChargeLimit(.limits([.init(soc: 80, reason: "manualChargeLimit", terminated: false)]))) -> AppModel {
        let mac = FakeMac(policy: policy)
        mac.installed = installed
        mac.level.percent = 80
        mac.setupStatus = setup
        macs.append(mac)
        let model = mac.launch { $0.readSystemLimit = limit.map { l in { l } } }
        mac.run(20, model: model)
        return model
    }

    @Test func withoutTheHelperTopUpNeedsTheHelper() {
        let model = start(installed: false, policy: .disabled, setup: nil)
        #expect(model.feature(.topUp)?.title == "Needs helper")
        #expect(model.topUpBlocker?.short == "Needs helper")
        #expect(model.feature(.discharge)?.title == "Needs helper")
        #expect(model.feature(.chargeLimit)?.title == "Held by macOS")
    }

    @Test func withTheHelperTopUpWaitsForTheLimitCheckAndSaysSo() {
        let model = start()
        #expect(model.feature(.topUp)?.state == .writeDisabled)
        #expect(model.feature(.topUp)?.title == "Waiting for limit check")
        #expect(model.topUpBlocker?.short == "Waiting for limit check")
        #expect(model.topUpBlocker?.full.contains("macOS Charge Limit check") == true)
        #expect(model.canUse(.discharge), "the charger switch passed")
        #expect(model.unavailableReason(.highPowerRules).short == "Waiting for Energy Mode check",
                "not the charger's words for every feature")
    }

    @Test func aFailedCheckSaysItDidntPass() {
        let model = start(policy: .disabled, setup: SetupStatus(features: [checkState(.adapterControl, .failed)]))
        #expect(model.feature(.calibration)?.title == "Didn't pass")
        #expect(model.unavailableReason(.discharge) == ("The charger switch check didn't pass on this Mac", "Didn't pass"))
    }

    @Test func withMacOSsLimitOffTheLimitAsksForSystemSettings() {
        let model = start(limit: SystemChargeLimit(.none))
        #expect(model.macOSLimitOff)
        #expect(model.feature(.chargeLimit)?.title == "Turn on Charge Limit")
        #expect(model.feature(.topUp)?.title == "No limit to lift")
        #expect(!model.limitControlEditable, "nothing holds a limit: no control that does nothing")
        #expect(model.nothingHoldsALimit)
    }

    /// An unread limit (no reading yet, or macOS silent on battery with nothing saved) isn't "off".
    @Test func anUnreadLimitIsntCalledOff() {
        let model = start(limit: nil)
        #expect(!model.macOSLimitOff)
        #expect(model.feature(.chargeLimit)?.title == "Waiting for limit check")
        let silent = start(limit: SystemChargeLimit(.unknown(MacOSLimitTracker.notReportedOnBattery)))
        #expect(!silent.macOSLimitOff)
    }

    /// "Needs helper" leads to the Helper section and its Install button; a feature waiting
    /// for a check leads to that check's row.
    @Test func aBadgeLeadsToWhatItWaitsFor() {
        let noHelper = start(installed: false, policy: .disabled, setup: nil)
        #expect(noHelper.hardwareTarget(for: FeatureID.topUp.rawValue) == .helper)
        #expect(noHelper.hardwareTarget(for: FeatureID.discharge.rawValue) == .helper)
        let waiting = start()
        #expect(waiting.hardwareTarget(for: FeatureID.topUp.rawValue) == .setup(.macOSChargeLimit))
        #expect(waiting.hardwareTarget(for: FeatureID.highPowerRules.rawValue) == .setup(.powerMode))
        #expect(waiting.hardwareTarget(for: FeatureID.discharge.rawValue) == .feature(FeatureID.discharge.rawValue), "it works")
        let off = start(limit: SystemChargeLimit(.none))
        #expect(off.hardwareTarget(for: FeatureID.chargeLimit.rawValue) == .setup(.macOSChargeLimit), "where Battery Settings… is")
    }

    /// With the helper running and nothing about charging on yet, the Monitoring only banner
    /// says which charging checks wait and why, never that nothing has passed while Energy Mode has.
    @Test func theBannerSaysWhichChargingChecksWait() {
        let energyOnly = start(policy: WritePolicy(powerMode: true), setup: SetupStatus(features: [
            checkState(.powerMode, .passed, stamp: AppModel.machineStamp), checkState(.adapterControl),
            checkState(.macOSChargeLimit), checkState(.powerMetrics)]))
        #expect(!energyOnly.canUse(.chargeLimit) && !energyOnly.canUse(.discharge) && energyOnly.canUse(.lowPowerMode),
                "the banner shows, and Low Power Mode works")
        let words = energyOnly.chargingWaitWords
        #expect(words == "Plateau doesn't change charging yet. Its helper runs the charger switch and macOS Charge Limit checks by itself.")
        let failed = start(policy: .disabled, setup: SetupStatus(features: [checkState(.adapterControl, .failed), checkState(.macOSChargeLimit)]))
        #expect(failed.chargingWaitWords == "Plateau doesn't change charging yet. Its helper runs the macOS Charge Limit check by itself. The charger switch check didn't pass; you can run it again.")
        let stopped = start(policy: .disabled, setup: SetupStatus(features: [
            checkState(.adapterControl, .stopped, detail: CheckRecord.stoppedByYou), checkState(.macOSChargeLimit)]))
        #expect(stopped.chargingWaitWords == "Plateau doesn't change charging yet. Its helper runs the macOS Charge Limit check by itself. Start the charger switch check again on Hardware & Safety to switch it on.")
        let limitOff = start(policy: .disabled, limit: SystemChargeLimit(.none))
        #expect(limitOff.chargingWaitWords.hasSuffix("macOS's Charge Limit is off. Turn it on in System Settings → Battery → Charging, at 90% or lower, so its check can run."))
        #expect(!limitOff.chargingWaitWords.contains("macOS Charge Limit check"))
    }

    /// The renderer's preview pretends macOS's limit; the limit check's row reads that, not "waiting for
    /// a reading" under a banner that names the limit.
    @Test func thePreviewsLimitCheckReadsThePretendLimit() {
        let model = AppModel(launchMode: .simulationOnly, persist: false)
        model.previewProbe = HardwareProbe(smcAvailable: true, adapterControl: .chie)
        model.tick(advanceSimulation: false)
        model.previewMacOSLimit = 80
        #expect(model.setupWaiting(for: .macOSChargeLimit)?.contains("a reading of macOS") != true)
        model.previewMacOSLimit = nil
        #expect(model.setupWaiting(for: .macOSChargeLimit) == SetupRow.chargeLimitOffWaiting)
    }

    @Test func theLimitControlWorksOnlyWhereSomethingHoldsIt() {
        let held = start()
        #expect(!held.limitControlEditable && !held.nothingHoldsALimit, "macOS holds 80%; Plateau can't change it yet")
        let settable = start(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true),
                             setup: SetupStatus(features: SetupFeature.allCases.map { checkState($0, .passed, stamp: AppModel.machineStamp) }))
        #expect(settable.canSetMacOSLimit && settable.limitControlEditable)
    }

    /// With macOS's limit off, nothing stops the charge: the gauge marks no limit and the line under it
    /// names none, beside "Charge limit: Off" (no "Limit 80%", no "Above the 80% limit").
    @Test func withNothingHoldingALimitTheGaugeNamesNone() {
        let held = start()
        #expect(held.gaugeShowsLimit)
        let off = start(limit: SystemChargeLimit(.none))
        #expect(off.nothingHoldsALimit)
        #expect(!off.gaugeShowsLimit)
        #expect(off.reasonLineUnderGauge == nil, "the readout already says plugged in, not charging")
        let mac = macs[macs.count - 1]
        mac.charging = true
        mac.run(10, model: off)
        #expect(off.reasonLineUnderGauge == "Charging to 100%")
    }
}

/// Each setup row says what a pass of its check switches on, in the names the rest of the
/// app uses, and the limit's row says what to do when macOS's Charge Limit is off (#2).
@Suite("Setup story: setup rows")
struct SetupRowStoryTests {
    @Test func eachRowSaysWhatItTurnsOn() {
        #expect(SetupRow.turnsOn(.adapterControl) == "Turns on: Discharge, Calibration and Heat protection")
        #expect(SetupRow.turnsOn(.macOSChargeLimit) == "Turns on: changing the limit from Plateau, Top up, Pause charging and Heat protection")
        #expect(SetupRow.turnsOn(.powerMode) == "Turns on: Low Power Mode and High Power Mode")
        #expect(SetupRow.turnsOn(.powerMetrics) == "Turns on: CPU, GPU and Neural Engine power on Overview")
        // Every feature the check really switches on (tested against the matrix above) is named.
        let words: [FeatureID: String] = [.chargeLimit: "limit", .topUp: "Top up", .pauseCharging: "Pause charging", .heatProtection: "Heat protection",
                                          .discharge: "Discharge", .calibration: "Calibration", .lowPowerMode: "Low Power Mode",
                                          .highPowerRules: "High Power Mode", .powerBreakdown: "power"]
        for f in SetupFeature.allCases {
            for id in f.turnsOn { #expect(SetupRow.turnsOn(f).contains(words[id]!), "\(f) names \(id)") }
        }
    }

    @Test func titlesUseTheAppsOneVocabulary() {
        #expect(SetupFeature.allCases.map(SetupRow.title) == ["Power by component", "Energy Mode", "Charger switch", "macOS's Charge Limit"])
        #expect(SetupBanner.text(.adapterControl) == "Checking charger switch on this Mac")
        #expect(SetupBanner.text(.macOSChargeLimit) == "Checking macOS's Charge Limit on this Mac")
        #expect(SetupBanner.text(.powerMetrics) == "Checking power by component on this Mac")
    }

    @Test func withoutTheHelperEachRowSaysWhenItRuns() {
        #expect(SetupRow.beforeHelper == "Runs once the helper is installed")
    }
}

@Suite("Setup story: the limit's setup row with macOS's Charge Limit off")
@MainActor
final class ChargeLimitOffRowTests {
    private var macs: [FakeMac] = []

    @Test func itSaysToTurnOnChargeLimitNotThatPlateauCantCheck() {
        let mac = FakeMac()
        mac.level.percent = 80
        macs.append(mac)
        let model = mac.launch { $0.readSystemLimit = { SystemChargeLimit(.none) } }
        mac.run(20, model: model)
        #expect(model.setupWaiting(for: .macOSChargeLimit) == SetupRow.chargeLimitOffWaiting)
        #expect(SetupRow.chargeLimitOffWaiting.contains("System Settings → Battery"))
        #expect(model.setupWaiting(for: .adapterControl) == nil, "other rows are unchanged")
    }
}
