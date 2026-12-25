import Foundation
import Testing

/// The decisions about macOS's own Charge Limit readings, now a Core type with no I/O.
/// The model-level tests (MacOSLimitTests, AppStateTests) still run them through AppModel unchanged.
@Suite("macOS's limit: what a reading means (Core, no I/O)")
struct MacOSLimitTrackerTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 788_000_000)
    func limit(_ v: Int, manual: Bool = true) -> SystemChargeLimit {
        SystemChargeLimit(.limits([.init(soc: v, reason: manual ? "manualChargeLimit" : nil, terminated: false)]))
    }
    let none = SystemChargeLimit(.none)
    let unknown = SystemChargeLimit(.unknown("pmset timed out"))
    func plugged(_ p: Int = 70, charging: Bool = false) -> MacOSLimitTracker.Battery { .init(percent: p, pluggedIn: true, charging: charging) }
    func onBattery(_ p: Int = 70) -> MacOSLimitTracker.Battery { .init(percent: p, pluggedIn: false, charging: false) }

    @Test func readIntervalFollowsWhatIsWaiting() {
        var t = MacOSLimitTracker()
        #expect(t.readInterval(onCharger: true) == 60)
        t.sent(85, at: t0)
        #expect(t.readInterval(onCharger: false) == 5)
        t.pending = nil
        t.awaiting = .init(value: 85, fromPercent: 70, sentAt: t0)
        #expect(t.readInterval(onCharger: true) == 15 && t.readInterval(onCharger: false) == 60)
    }

    @Test func aGoodReadingIsKeptThroughBriefFailures() {
        var t = MacOSLimitTracker()
        #expect(t.absorb(limit(80), battery: plugged(), now: t0).reportChanged)
        #expect(!t.absorb(limit(80), battery: plugged(), now: t0 + 60).reportChanged, "same report: nothing to save")
        _ = t.absorb(unknown, battery: plugged(), now: t0 + 120)
        #expect(t.reading == limit(80), "inside the grace")
        _ = t.absorb(unknown, battery: plugged(), now: t0 + 60 + MacOSLimitTracker.grace + 1)
        #expect(t.reading == unknown, "past it")
        #expect(t.lastReported == .init(limit: 80, reason: "manualChargeLimit", at: t0 + 60))
    }

    @Test func aSentLimitIsConfirmedWaitsForTheNextPercentOrIsReported() {
        var t = MacOSLimitTracker()
        _ = t.absorb(limit(80), battery: plugged(), now: t0)
        t.sent(90, at: t0)
        #expect(t.absorb(limit(90), battery: plugged(), now: t0 + 5).message == nil)
        #expect(t.pending == nil && t.awaiting == nil)

        // Not shown within the window while charging: waits for the next percent.
        t.sent(85, at: t0 + 10)
        _ = t.absorb(limit(90), battery: plugged(70, charging: true), now: t0 + 20)
        #expect(t.pending != nil, "still inside the window")
        _ = t.absorb(limit(90), battery: plugged(70, charging: true), now: t0 + 41)
        #expect(t.pending == nil && t.awaiting == .init(value: 85, fromPercent: 70, sentAt: t0 + 10))
        // The percent changes: macOS gets the grace, then it's reported.
        _ = t.absorb(limit(90), battery: plugged(71, charging: true), now: t0 + 100)
        #expect(t.awaiting?.triggeredAt == t0 + 100)
        let late = t.absorb(limit(90), battery: plugged(71, charging: true), now: t0 + 100 + MacOSLimitTracker.awaitingGrace + 1)
        #expect(late.message == "macOS hasn't taken the 85% Charge Limit; it still reports 90%. Set it in System Settings → Battery → Charging.")
        #expect(t.awaiting == nil)

        // Not charging: reported at once when the window ends.
        t.sent(95, at: t0 + 300)
        let missed = t.absorb(limit(90), battery: plugged(71), now: t0 + 331)
        #expect(missed.message == "macOS hasn't shown the 95% limit yet; it reports 90%.")
    }

    /// A clock that was changed, or a night asleep, uses up none of the time macOS gets.
    @Test(arguments: [-7200.0, 7200, 172_800]) func aClockChangeDoesntUseUpTheWait(step: Double) {
        var t = MacOSLimitTracker()
        t.sent(85, at: t0)
        #expect(t.absorb(limit(80), battery: plugged(70, charging: true), now: t0 + 31).message == nil && t.awaiting?.value == 85)
        #expect(t.absorb(limit(80), battery: plugged(71, charging: true), now: t0 + 40).message == nil)
        #expect(t.absorb(limit(80), battery: plugged(71, charging: true), now: t0 + step).message == nil)
        #expect(t.absorb(limit(80), battery: plugged(71, charging: true), now: t0 + step + 60).message == nil)
        #expect(t.absorb(limit(80), battery: plugged(71, charging: true), now: t0 + step + 100).message != nil, "then it's overdue as usual")
    }

    @Test func aFailedReadSaysNothingAboutALimitJustSent() {
        var t = MacOSLimitTracker()
        t.sent(61, at: t0)
        #expect(t.absorb(SystemChargeLimit(.unknown("timed out")), battery: plugged(61), now: t0 + 31).message == nil)
        #expect(t.awaiting?.value == 61)
        #expect(t.absorb(limit(61), battery: plugged(61), now: t0 + 60).message == nil && t.awaiting == nil)
    }

    @Test func anAwaitedLimitGivesUpAtTheCap() {
        var t = MacOSLimitTracker()
        t.awaiting = .init(value: 85, fromPercent: 70, sentAt: t0)
        for s in stride(from: 0, through: MacOSLimitTracker.awaitingCap, by: 60) {
            #expect(t.absorb(limit(80), battery: plugged(70, charging: true), now: t0 + s).message == nil)
        }
        #expect(t.absorb(limit(80), battery: plugged(70, charging: true), now: t0 + MacOSLimitTracker.awaitingCap + 1).message != nil)
    }

    /// One "not charging" reading in the middle of a charge isn't the end of it: macOS still waits for the
    /// next percent, so nothing is reported as not taken.
    @Test func oneOddNotChargingReadingDoesntStartTheGrace() {
        var t = MacOSLimitTracker()
        t.awaiting = .init(value: 61, fromPercent: 60, sentAt: t0)
        _ = t.absorb(limit(80), battery: plugged(60), now: t0 + 60)
        #expect(t.awaiting?.triggeredAt == t0 + 60)
        _ = t.absorb(limit(80), battery: plugged(60, charging: true), now: t0 + 65)
        #expect(t.absorb(limit(80), battery: plugged(60, charging: true), now: t0 + 61 + MacOSLimitTracker.awaitingGrace).message == nil)
        #expect(t.awaiting?.value == 61)
    }

    @Test func silenceOnBatteryKeepsTheLastReport() {
        var t = MacOSLimitTracker()
        _ = t.absorb(limit(80), battery: plugged(), now: t0)
        _ = t.absorb(none, battery: onBattery(), now: t0 + 60)
        #expect(t.reading == limit(80) && t.fromEarlierReport && t.lastGood == t0 + 60)
        // Back on the charger, a real "no limit" counts.
        _ = t.absorb(none, battery: plugged(), now: t0 + 120)
        #expect(t.reading == none && !t.fromEarlierReport)
    }

    @Test func silenceAtLaunchGoesByTheSavedReportOrSaysItCantTell() {
        var saved = MacOSLimitTracker()
        saved.lastReported = .init(limit: 80, reason: "manualChargeLimit", at: t0)
        _ = saved.absorb(none, battery: onBattery(), now: t0 + 60)
        #expect(saved.reading?.effectiveLimit == 80 && saved.reading?.isManual == true && saved.fromEarlierReport)

        var nothing = MacOSLimitTracker()
        _ = nothing.absorb(none, battery: onBattery(), now: t0)
        #expect(nothing.reading == SystemChargeLimit(.unknown(MacOSLimitTracker.notReportedOnBattery)) && !nothing.fromEarlierReport)
    }

    @Test func aSentLimitWaitsForTheChargerWhileMacOSIsSilent() {
        var t = MacOSLimitTracker()
        _ = t.absorb(limit(80), battery: plugged(), now: t0)
        t.sent(90, at: t0)
        _ = t.absorb(none, battery: onBattery(64), now: t0 + 5)
        #expect(t.pending == nil && t.awaiting == .init(value: 90, fromPercent: 64, sentAt: t0 + 5))
        _ = t.absorb(none, battery: onBattery(60), now: t0 + 2000)
        #expect(t.awaiting == .init(value: 90, fromPercent: 60, sentAt: t0 + 2000), "the clock restarts while silent")
    }

    /// Saved with Plateau's state: the same keys as when the type lived in AppModel.
    @Test func theReportedLimitEncodesAsBefore() throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        let json = String(decoding: try e.encode(MacOSLimitTracker.ReportedLimit(limit: 80, reason: "manualChargeLimit", at: t0)), as: UTF8.self)
        #expect(json == #"{"at":788000000,"limit":80,"reason":"manualChargeLimit"}"#)
        let old = try JSONDecoder().decode(AppModel.ReportedLimit.self, from: Data(#"{"at":788000000}"#.utf8))
        #expect(old == .init(limit: nil, reason: nil, at: t0))
    }

    /// System Settings can't set less than 80%, so it isn't offered as the way to a lower limit.
    @Test func aLimitUnder80NotTakenDoesntPointToSystemSettings() {
        var t = MacOSLimitTracker()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let at90 = SystemChargeLimit(.limits([.init(soc: 90, reason: "manualChargeLimit", terminated: false)]))
        t.sent(60, at: t0)
        _ = t.absorb(at90, battery: .init(percent: 85, pluggedIn: true, charging: true), now: t0 + 31)
        _ = t.absorb(at90, battery: .init(percent: 86, pluggedIn: true, charging: true), now: t0 + 60)
        let late = t.absorb(at90, battery: .init(percent: 86, pluggedIn: true, charging: true), now: t0 + 200)
        #expect(late.message == "macOS hasn't taken the 60% Charge Limit; it still reports 90%. This Mac may not take limits under 80%: try 80% or more.")
    }
}
