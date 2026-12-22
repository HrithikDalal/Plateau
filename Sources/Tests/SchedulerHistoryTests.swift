import Foundation
import Testing

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 1, _ min: Int = 0) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

@Suite("Scheduler")
struct SchedulerTests {
    let sched = Scheduler(calendar: utc)

    @Test func dailyNext() {
        let t = ScheduledTask(action: .topUp, start: date(2026, 12, 1), rule: .daily)
        #expect(sched.nextOccurrence(of: t, after: date(2026, 12, 17, 2)) == date(2026, 12, 18))
    }

    @Test func weekdaysSkipWeekend() {
        // 2026-12-18 is a Friday.
        let t = ScheduledTask(action: .topUp, start: date(2026, 12, 1), rule: .weekdays)
        #expect(sched.nextOccurrence(of: t, after: date(2026, 12, 18, 2)) == date(2026, 12, 21))
    }

    @Test func weeklyChosenDays() {
        // Mon(2), Wed(4), Fri(6). After Fri 18 Dec → Mon 21 Dec.
        let t = ScheduledTask(action: .topUp, start: date(2026, 12, 1), rule: .weekly([2, 4, 6]))
        #expect(sched.nextOccurrence(of: t, after: date(2026, 12, 18, 2)) == date(2026, 12, 21))
        #expect(sched.nextOccurrence(of: t, after: date(2026, 12, 21, 2)) == date(2026, 12, 23))
    }

    @Test func everyTwoWeeks() {
        let t = ScheduledTask(action: .startCalibration, start: date(2026, 12, 1), rule: .everyTwoWeeks)
        #expect(sched.nextOccurrence(of: t, after: date(2026, 12, 2)) == date(2026, 12, 15))
    }

    @Test func monthlyClampsToLastDay() {
        let t = ScheduledTask(action: .startCalibration, start: date(2027, 1, 31), rule: .monthly)
        #expect(sched.nextOccurrence(of: t, after: date(2027, 2, 1)) == date(2027, 2, 28))
        #expect(sched.nextOccurrence(of: t, after: date(2027, 3, 1)) == date(2027, 3, 31), "no drift after a short month")
    }

    @Test func yearlyLeapDay() {
        let t = ScheduledTask(action: .topUp, start: date(2028, 2, 29), rule: .yearly)
        #expect(sched.nextOccurrence(of: t, after: date(2028, 3, 1)) == date(2029, 2, 28))
    }

    @Test func onceRunsOnce() {
        let t = ScheduledTask(action: .topUp, start: date(2026, 12, 20), rule: .once)
        #expect(sched.nextOccurrence(of: t, after: date(2026, 12, 19)) == date(2026, 12, 20))
        #expect(sched.nextOccurrence(of: t, after: date(2026, 12, 20)) == nil)
    }

    @Test func runsOnTimeAndMarksHandled() {
        let t = ScheduledTask(action: .topUp, start: date(2026, 12, 1), rule: .daily)
        let (u, d) = sched.evaluate(t, now: date(2026, 12, 17, 1, 3), catchUpMissed: false)
        #expect(d == .run(date(2026, 12, 17)))
        let (_, again) = sched.evaluate(u, now: date(2026, 12, 17, 1, 5), catchUpMissed: false)
        #expect(again == nil, "same occurrence must not run twice")
    }

    @Test func missedTaskSkippedUnlessCatchUp() {
        let t = ScheduledTask(action: .topUp, start: date(2026, 12, 1), rule: .daily)
        let now = date(2026, 12, 17, 9)   // 8 hours late
        #expect(sched.evaluate(t, now: now, catchUpMissed: false).1 == .skip(date(2026, 12, 17)))
        #expect(sched.evaluate(t, now: now, catchUpMissed: true).1 == .run(date(2026, 12, 17)))
    }

    @Test func disabledTaskNeverRuns() {
        var t = ScheduledTask(action: .topUp, start: date(2026, 12, 1), rule: .daily)
        t.enabled = false
        #expect(sched.evaluate(t, now: date(2026, 12, 17, 1, 1), catchUpMissed: true).1 == nil)
    }

    @Test func longRunningScheduleIsFast() {
        let t = ScheduledTask(action: .topUp, start: date(2020, 1, 1), rule: .weekdays)
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = sched.nextOccurrence(of: t, after: date(2026, 12, 18, 2)) }
        #expect(elapsed < .milliseconds(50))
    }
}

@Suite("History")
struct HistoryTests {
    @Test func downsamplesAndExpires() {
        var h = BatteryHistory(interval: 60, retention: 3600)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<200 {
            h.record(BatterySnapshot(timestamp: base + Double(i * 30), percent: 50, isPluggedIn: true, isCharging: false))
        }
        // 200 readings over 100 minutes at 30 s → ≤ 1 per minute, and only the last hour kept.
        #expect(h.samples.count <= 61)
        #expect(h.samples.first!.timestamp >= h.samples.last!.timestamp - 3600, "nothing older than the retention window")
        #expect(h.samples.last!.timestamp.timeIntervalSince(h.samples.first!.timestamp) > 3500, "but the window is still full")
    }
}

@Suite("Feature matrix and write policy")
struct FeatureMatrixTests {
    let thisMac = HardwareProbe(smcAvailable: true, chargeInhibit: nil, adapterControl: .chie, magsafeLED: true,
                                temperatureKeys: ["TB0T", "TB1T", "TB2T"], systemPowerKey: "PSTR", adapterPowerKey: "PDTR")

    private func state(_ m: [FeatureStatus], _ name: String) -> FeatureState? { m.first { $0.name == name }?.state }

    @Test func macOSHoldingALimitIsShownAsHeldByMacOS() {
        let m = FeatureMatrix.evaluate(probe: thisMac, helperConnected: false, macOSLimit: 80)
        let limit = m.first { $0.name == "Charge limit" }
        #expect(limit?.state == .byMacOS)
        #expect(limit?.detail.contains("80%") == true)
        #expect(state(m, "Sailing mode") == .byMacOS, "macOS holds the battery under its limit without charging")
        #expect(state(m, "Heat protection") == .needsHelper, "the charger switch can stop the charge")
        #expect(state(m, "Keep limit when app is closed") == .byMacOS, "macOS's limit outlives Plateau")
        #expect(state(m, "Top Up") == .unsupported, "nothing Plateau may lift while setting the limit is off")
    }

    @Test func settingMacOSsLimitMakesTopUpAndTheLimitWorkWithTheHelper() {
        let policy = WritePolicy(adapterControl: true, macOSChargeLimit: true)
        let on = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true, policy: policy, macOSLimit: 80)
        #expect(state(on, "Charge limit") == .works && state(on, "Top Up") == .works)
        #expect(state(on, "Sailing mode") == .byMacOS && state(on, "Heat protection") == .works)
        #expect(on.first { $0.name == "Heat protection" }?.detail.contains("not yet tried on this Mac") == true)
        let noCharger = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true,
                                               policy: WritePolicy(macOSChargeLimit: true), macOSLimit: 80)
        #expect(state(noCharger, "Heat protection") == .writeDisabled, "it needs the charger switch's check")
        let off = FeatureMatrix.evaluate(probe: thisMac, helperConnected: false, policy: policy, macOSLimit: 80)
        #expect(state(off, "Charge limit") == .needsHelper && state(off, "Top Up") == .needsHelper)
    }

    /// Without a pause switch, the rows nothing can do here aren't listed, and stay unusable, so a
    /// saved setting for one never steers anything.
    @Test func withoutAPauseSwitchTheRowsNothingCanDoAreHidden() {
        let hiddenHere: Set<String> = ["Stop charging when sleeping", "Prevent sleep until limit", "Control while asleep / powered off"]
        for helper in [false, true] {
            let m = FeatureMatrix.evaluate(probe: thisMac, helperConnected: helper,
                                           policy: helper ? WritePolicy(adapterControl: true, macOSChargeLimit: true) : .disabled,
                                           macOSLimit: 80)
            #expect(Set(m.filter(\.hidden).map(\.name)) == hiddenHere)
            #expect(m.filter(\.hidden).allSatisfy { $0.state == .unsupported })
        }
        // No limit from macOS either: sailing has nothing to stand on.
        let none = FeatureMatrix.evaluate(probe: thisMac, helperConnected: false)
        #expect(none.first { $0.name == "Sailing mode" }?.hidden == true)
        var probe = thisMac
        probe.chargeInhibit = .chte
        #expect(FeatureMatrix.evaluate(probe: probe, helperConnected: true).filter(\.hidden).isEmpty)
    }

    @Test func badgesSayNotPossibleAndNotNeededWhereTheGeneralWordsWouldMislead() {
        let m = FeatureMatrix.evaluate(probe: thisMac, helperConnected: false, macOSLimit: 80)
        func title(_ n: String) -> String? { m.first { $0.name == n }?.title }
        #expect(title("Sailing mode") == "Held by macOS")
        #expect(title("Top Up") == "No verified way here", "other unsupported rows keep the general words")
        var probe = thisMac
        probe.chargeInhibit = .chte
        let held = FeatureMatrix.evaluate(probe: probe, helperConnected: true)
        #expect(held.first { $0.name == "Prevent sleep until limit" }?.title == "Works")
    }

    @Test func anInhibitKeyStillTakesPrecedenceOverMacOSsLimit() {
        var probe = thisMac
        probe.chargeInhibit = .chte
        let m = FeatureMatrix.evaluate(probe: probe, helperConnected: true, macOSLimit: 80)
        #expect(state(m, "Charge limit") == .writeDisabled)
    }

    @Test func defaultPolicyDisablesEveryWrite() {
        let m = FeatureMatrix.evaluate(probe: thisMac, helperConnected: true)
        #expect(state(m, "Discharge / automatic discharge") == .writeDisabled, "key present is not enough")
        #expect(state(m, "MagSafe LED") == .writeDisabled)
        #expect(state(m, "Low Power Mode toggle") == .writeDisabled)
        #expect(state(m, "Charge limit") == .unsupported, "no inhibit key on this firmware")
        #expect(state(m, "Battery monitoring") == .works)
        #expect(state(m, "Battery temperature") == .works)
    }

    @Test func enabledPolicyStillNeedsHelper() {
        let m = FeatureMatrix.evaluate(probe: thisMac, helperConnected: false, policy: WritePolicy(adapterControl: true))
        #expect(state(m, "Discharge / automatic discharge") == .needsHelper)
        #expect(state(m, "Calibration") == .needsHelper)
    }

    @Test func missingKeysAreUnsupportedRegardlessOfPolicy() {
        let all = WritePolicy(adapterControl: true, chargeInhibit: true, magsafeLED: true, lowPowerMode: true)
        let m = FeatureMatrix.evaluate(probe: .none, helperConnected: true, policy: all)
        #expect(state(m, "Charge limit") == .unsupported)
        #expect(state(m, "Heat protection") == .unsupported)
        #expect(state(m, "Apps using significant energy") == .notImplemented)
    }

    @Test func policyPermitFallsBackToDefaults() {
        let req = AppliedState(allowCharging: false, adapterEnabled: false, led: .orange)
        let (s, refused) = WritePolicy.disabled.permit(req)
        #expect(s == .safeDefault)
        #expect(refused.count == 3)
        let (s2, refused2) = WritePolicy(adapterControl: true).permit(req)
        #expect(!s2.adapterEnabled && s2.allowCharging && s2.led == .system)
        #expect(refused2.count == 2)
    }

    @Test func policyFileMustBeRootOwnedAndNotWritableByOthers() {
        let json = Data(#"{"adapterControl": true, "chargeInhibit": false, "magsafeLED": false, "lowPowerMode": false, "evidence": {}, "verifiedOn": {"adapterControl": "Mac16,7 macOS 25D125"}}"#.utf8)
        let here = MachineIdentity(model: "Mac16,7", osBuild: "25D125")
        #expect(WritePolicy.load(data: json, ownerUID: 0, mode: 0o644, identity: here).0.adapterControl)
        #expect(!WritePolicy.load(data: json, ownerUID: 501, mode: 0o644, identity: here).0.adapterControl, "user-owned file ignored")
        #expect(!WritePolicy.load(data: json, ownerUID: 0, mode: 0o666, identity: here).0.adapterControl, "world-writable file ignored")
        #expect(!WritePolicy.load(data: Data("nope".utf8), ownerUID: 0, mode: 0o644, identity: here).0.anyEnabled, "malformed file ignored")
        #expect(!WritePolicy.load(data: nil, ownerUID: nil, mode: nil, identity: here).0.anyEnabled, "missing file = no writes")
    }

    @Test func anApprovalCountsOnlyOnTheMacAndMacOSBuildItWasCheckedOn() {
        let json = Data(#"{"adapterControl": true, "macOSChargeLimit": true, "verifiedOn": {"adapterControl": "Mac16,7 macOS 25D125", "macOSChargeLimit": "Mac16,7 macOS 25C56"}}"#.utf8)
        let (p, note) = WritePolicy.load(data: json, ownerUID: 0, mode: 0o644, identity: MachineIdentity(model: "Mac16,7", osBuild: "25D125"))
        #expect(p.adapterControl, "checked on this build")
        #expect(!p.macOSChargeLimit, "checked on an older build: off until checked again")
        #expect(note.contains("macOSChargeLimit") && note.contains("Mac16,7 macOS 25D125"))
        let otherMac = WritePolicy.load(data: json, ownerUID: 0, mode: 0o644, identity: MachineIdentity(model: "Mac15,3", osBuild: "25D125")).0
        #expect(!otherMac.anyEnabled, "another model: nothing carries over")
        let unstamped = Data(#"{"adapterControl": true}"#.utf8)
        #expect(!WritePolicy.load(data: unstamped, ownerUID: 0, mode: 0o644, identity: MachineIdentity(model: "Mac16,7", osBuild: "25D125")).0.adapterControl,
                "no stamp, no write")
    }

    @Test func disconnectAlwaysRestoresAdapter() {
        let s = AppliedState(allowCharging: false, adapterEnabled: false, led: .orange, holdOnDisconnect: true)
        #expect(s.afterDisconnect.adapterEnabled)
        #expect(!s.afterDisconnect.allowCharging, "hold requested: keep charging paused")
        let noHold = AppliedState(allowCharging: false, adapterEnabled: false, holdOnDisconnect: false)
        #expect(noHold.afterDisconnect.allowCharging)
    }
}
