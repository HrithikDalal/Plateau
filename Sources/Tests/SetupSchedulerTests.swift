import Foundation
import Testing

private let schedT0 = Date(timeIntervalSince1970: 1_800_000_000)
private let stamp = "Mac16,7 macOS 26C62"

@Suite("Setup scheduler")
struct SetupSchedulerTests {
    func battery(_ percent: Int = 60, plugged: Bool = true, ma: Int = 0) -> BatterySnapshot {
        BatterySnapshot(percent: percent, isPluggedIn: plugged, isCharging: ma >= 100, amperageMA: ma, gaugeUpdatedAt: 0)
    }
    func limit(_ l: Int?) -> SystemChargeLimit {
        SystemChargeLimit(l.map { .limits([.init(soc: $0, reason: "manualChargeLimit", terminated: false, drain: true)]) } ?? .none)
    }
    func record(_ f: SetupFeature, _ result: CheckResultKind, stamp: String = stamp, detail: String? = nil,
                switchedOff: Bool = false) -> CheckRecord {
        CheckRecord(feature: f, result: result, detail: detail, stamp: stamp, checkVersion: f.checkVersion,
                    helperSource: "test", finishedAt: schedT0, switchedOffByYou: switchedOff)
    }
    /// Every feature consented; `records` as given.
    func status(_ records: [CheckRecord] = [], running: SetupFeature? = nil) -> SetupStatus {
        SetupStatus(running: running.map { RunningCheck(feature: $0, startedAt: schedT0) },
                    features: SetupFeature.allCases.map { f in
                        SetupFeatureState(feature: f, consented: true, record: records.first { $0.feature == f })
                    })
    }
    func at(_ s: TimeInterval) -> Date { schedT0.addingTimeInterval(s) }

    /// The scheduler asks for a check only when the helper would start it: the same numbers on both sides.
    @Test func theConditionsAreTheHelpers() {
        #expect(SetupScheduler.chargerCheckMinimumPercent == AdapterVerification.minimumPercent)
        #expect(SetupScheduler.raiseBy == MacOSLimitVerification.raiseBy)
        #expect(SetupScheduler.underLimit == MacOSLimitVerification.underLimit)
        #expect(SetupScheduler.headroom == MacOSLimitVerification.headroom)
        #expect(SetupScheduler.noLimitMinimumPercent == MacOSLimitVerification.noLimitMinimumPercent)
        #expect(SetupScheduler.chargingMA == MacOSLimitVerification.chargingMA)
        #expect(SetupScheduler.offerGap > SetupCheckRunner.startGap)
    }

    @Test func orderIsMetricsModeAdapterLimitLED() {
        var sched = SetupScheduler()
        var records: [CheckRecord] = []
        let b = battery(82), l = limit(80)
        #expect(sched.next(status: status(records), battery: b, macOSLimit: l, busy: false, stamp: stamp, now: at(0)) == nil)
        var seen: [SetupFeature] = []
        var t: TimeInterval = 0
        for _ in 0..<6 {
            t += 121
            if let f = sched.next(status: status(records), battery: b, macOSLimit: l, busy: false, stamp: stamp, now: at(t)) {
                seen.append(f)
                records.append(record(f, .passed))
            }
        }
        #expect(seen == [.powerMetrics, .powerMode, .adapterControl, .macOSChargeLimit])
    }

    @Test func waitsTwoMinutesOfConditions() {
        var sched = SetupScheduler()
        let done = [record(.powerMetrics, .passed), record(.powerMode, .passed)]
        #expect(sched.next(status: status(done), battery: battery(plugged: false), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(0)) == nil)
        #expect(sched.next(status: status(done), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(1)) == nil)
        #expect(sched.next(status: status(done), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(120)) == nil)
        #expect(sched.next(status: status(done), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(122)) == .adapterControl)
    }

    @Test func adapterWaitsForCharger() {
        var sched = SetupScheduler()
        let done = [record(.powerMetrics, .passed), record(.powerMode, .passed)]
        for s in [0.0, 200, 400] {
            #expect(sched.next(status: status(done), battery: battery(plugged: false), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(s)) == nil)
        }
        #expect(SetupScheduler.waiting(for: .adapterControl, battery: battery(plugged: false), macOSLimit: limit(80)) == "Waiting: plug in the charger")
        #expect(SetupScheduler.waiting(for: .adapterControl, battery: battery(), macOSLimit: limit(80)) == nil)
    }

    @Test func limitOnFormConditions() {
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(82), macOSLimit: limit(80)) == nil)
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(95), macOSLimit: limit(80)) == "Waiting: the battery needs to be between 77% and 85%")
        // macOS holds a battery a point or two under its limit without charging: that still counts.
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(78), macOSLimit: limit(80)) == nil)
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(77), macOSLimit: limit(80)) == nil)
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(76), macOSLimit: limit(80)) == "Waiting: the battery needs to be between 77% and 85%")
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(82, plugged: false), macOSLimit: limit(80)) == "Waiting: plug in the charger")
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(82, ma: 500), macOSLimit: limit(80)) != nil, "charging: no response to tell apart")
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(96), macOSLimit: limit(95)) != nil, "a limit above 90% can't be raised by 10")
    }

    @Test func noLimitFormOnlyWhenApproved() {
        let done = SetupFeature.allCases.filter { $0 != .macOSChargeLimit }.map { record($0, .passed) }
        var sched = SetupScheduler()
        for s in [0.0, 200, 400] {
            #expect(sched.next(status: status(done), battery: battery(88, ma: 300), macOSLimit: limit(nil), busy: false, stamp: stamp, now: at(s)) == nil)
        }
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(88, ma: 300), macOSLimit: limit(nil))
                == "Waiting: Plateau can't check this yet on a Mac with no limit set")
        // Once the form is approved, the same moment qualifies.
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(88, ma: 300), macOSLimit: limit(nil), noLimitApproved: true) == nil)
        #expect(SetupScheduler.waiting(for: .macOSChargeLimit, battery: battery(84, ma: 300), macOSLimit: limit(nil), noLimitApproved: true)
                == "Waiting: the battery needs to be at 85% or more and charging")
    }

    @Test func failedIsNotRetried() {
        var sched = SetupScheduler()
        let records = [record(.powerMetrics, .failed, detail: "no CPU reading")]
        _ = sched.next(status: status(records), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(0))
        #expect(sched.next(status: status(records), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(200)) == .powerMode)
    }

    @Test func refusedIsRetriedWhenConditionsReturn() {
        var sched = SetupScheduler()
        let records = [record(.powerMetrics, .passed), record(.powerMode, .passed),
                       record(.adapterControl, .refused, detail: "plug in the charger first")]
        #expect(sched.next(status: status(records), battery: battery(plugged: false), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(0)) == nil)
        #expect(sched.next(status: status(records), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(10)) == nil)
        #expect(sched.next(status: status(records), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(140)) == .adapterControl)
    }

    @Test func switchedOffIsLeftAlone() {
        var sched = SetupScheduler()
        let records = [record(.powerMetrics, .passed, switchedOff: true)]
        _ = sched.next(status: status(records), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(0))
        #expect(sched.next(status: status(records), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(200)) == .powerMode)
        // Even after a macOS update.
        var later = SetupScheduler()
        let old = [record(.powerMetrics, .passed, stamp: "Mac16,7 macOS 26C10", switchedOff: true)]
        _ = later.next(status: status(old), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(0))
        #expect(later.next(status: status(old), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(200)) == .powerMode)
    }

    @Test func nothingWhileBusy() {
        var sched = SetupScheduler()
        _ = sched.next(status: status(), battery: battery(), macOSLimit: limit(80), busy: true, stamp: stamp, now: at(0))
        #expect(sched.next(status: status(), battery: battery(), macOSLimit: limit(80), busy: true, stamp: stamp, now: at(200)) == nil)
        #expect(sched.next(status: status(running: .powerMode), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(400)) == nil)
    }

    @Test func notConsentedIsNeverOffered() {
        var sched = SetupScheduler()
        let none = SetupStatus(features: SetupFeature.allCases.map { SetupFeatureState(feature: $0, consented: false) })
        _ = sched.next(status: none, battery: battery(82), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(0))
        #expect(sched.next(status: none, battery: battery(82), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(300)) == nil)
    }

    @Test func anOfferIsNotRepeatedWithinTheHour() {
        var sched = SetupScheduler()
        _ = sched.next(status: status(), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(0))
        #expect(sched.next(status: status(), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(121)) == .powerMetrics)
        // The helper refused (no record changed): not asked again every tick.
        #expect(sched.next(status: status(), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(400)) == .powerMode)
        #expect(sched.next(status: status(), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(800)) == .adapterControl)
        #expect(sched.next(status: status(), battery: battery(), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(3800)) == .powerMetrics)
    }

    /// The helper times its hour from when a request reaches it, a moment after the app's tick. Ticks
    /// divide the hour, so an offer made exactly an hour after the last could arrive a millisecond early:
    /// refused, and the check waited a second hour.
    @Test func theNextOfferReachesTheHelperAfterItsHour() {
        let rig = SetupRig(consent: [.adapterControl])
        var outcome = SetupCheckOutcome.unplugged          // unplugged midway: tried again later
        rig.checks[.adapterControl] = { _, _ in outcome }
        let others = [record(.powerMetrics, .passed), record(.powerMode, .passed), record(.macOSChargeLimit, .passed)]
        var sched = SetupScheduler()
        var starts: [Date] = [], refusals: [String] = []
        var latency = 0.004
        for tick in 0...(2 * 3600 / 5) {
            let t = at(Double(tick) * 5)
            let records = others + [rig.store.record(.adapterControl)].compactMap { $0 }
            guard let f = sched.next(status: status(records), battery: battery(), macOSLimit: limit(80), busy: false,
                                     stamp: stamp, now: t) else { continue }
            rig.now = t.addingTimeInterval(latency)
            if let why = rig.runner.run(f) { refusals.append(why) } else { starts.append(rig.now) }
            latency = 0.001
            outcome = .passed(evidence: "checked")
        }
        #expect(refusals.isEmpty, "\(refusals)")
        #expect(starts.count == 2)
        if starts.count == 2 { #expect(starts[1].timeIntervalSince(starts[0]) < 3600 + 2 * 60, "about an hour apart, not two") }
    }

    /// After a macOS update every pass is stale, and Plateau's own held limit doesn't
    /// stop the re-checks.
    @Test func macOSUpdateRechecksWithPlateausLimitHeld() {
        var sched = SetupScheduler()
        let old = "Mac16,7 macOS 26C10"
        let records = [record(.powerMetrics, .passed), record(.powerMode, .passed),
                       record(.adapterControl, .passed, stamp: old), record(.macOSChargeLimit, .passed, stamp: old)]
        _ = sched.next(status: status(records), battery: battery(80), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(0))
        #expect(sched.next(status: status(records), battery: battery(80), macOSLimit: limit(80), busy: false, stamp: stamp, now: at(130)) == .adapterControl)
    }
}
