import Foundation
import Testing

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let limitName = SetupFeature.macOSChargeLimit.rawValue

@Suite("The limit on trial: is it kept?")
struct LimitTrialWatchTests {
    private func reported(_ l: Int?) -> SystemChargeLimit {
        SystemChargeLimit(l.map { .limits([.init(soc: $0, reason: "manualChargeLimit", terminated: false)]) } ?? .none)
    }

    /// One look a minute for `minutes`, until a verdict.
    private func run(_ w: LimitTrialWatch, from start: inout Double, minutes: Int, limit: Int?, reports: Int?, percent: Int, mA: Int, inputW: Double? = 40,
                     every: Double = 60) -> LimitTrialWatch.Verdict {
        for _ in 0..<minutes {
            let v = w.look(.init(limitOn: limit, reported: reported(reports), percent: percent, amperageMA: mA, inputW: { inputW }, at: t0 + start))
            start += every
            if v != .watching { return v }
        }
        return .watching
    }

    @Test func afterAnUpdateRestingAtTheLimitIsEnough() {
        let w = LimitTrialWatch(needsChange: false); var t = 0.0
        #expect(run(w, from: &t, minutes: 5, limit: 80, reports: 80, percent: 80, mA: 0) == .watching, "4 minutes")
        #expect(run(w, from: &t, minutes: 1, limit: 80, reports: 80, percent: 80, mA: 0) == .kept("macOS held 80% in ordinary use after a macOS update"))
    }

    /// On a first setup a limit set in System Settings proves nothing about Plateau's writes.
    @Test func onAFirstSetupMacOSMustAlsoTakeAChange() {
        let w = LimitTrialWatch(needsChange: true); var t = 0.0
        #expect(run(w, from: &t, minutes: 60, limit: 80, reports: 80, percent: 80, mA: 0) == .watching)
        w.wrote(75)
        #expect(run(w, from: &t, minutes: 3, limit: 75, reports: 80, percent: 80, mA: 0) == .watching, "not listed yet")
        #expect(run(w, from: &t, minutes: 7, limit: 75, reports: 75, percent: 79, mA: -1500, inputW: 0.2) == .kept("macOS took a limit Plateau set, and held 75% in ordinary use"),
                "running down to the limit on the battery, charger connected")
    }

    /// The battery helping a busy Mac isn't macOS holding a limit; nor is a full battery, one well under
    /// its limit, or a rest broken by sleep.
    @Test func whatIsntHolding() {
        for (percent, mA, input, every) in [(80, -400, 60.0, 60.0), (100, 0, 5, 60), (70, 0, 5, 60), (80, 900, 60, 60), (80, 0, 5, 200)] {
            let w = LimitTrialWatch(needsChange: false); var t = 0.0
            #expect(run(w, from: &t, minutes: 30, limit: 80, reports: 80, percent: percent, mA: mA, inputW: input, every: every) == .watching, "\(percent)% \(mA) mA")
        }
        let blind = LimitTrialWatch(needsChange: false); var t = 0.0
        #expect(run(blind, from: &t, minutes: 30, limit: 80, reports: 80, percent: 80, mA: -400, inputW: nil) == .watching, "no charger reading")
    }

    @Test func aLimitMacOSNeverTakesIsNotKept() {
        let w = LimitTrialWatch(needsChange: false); var t = 0.0
        #expect(run(w, from: &t, minutes: 60, limit: 75, reports: 80, percent: 60, mA: 2000) == .watching, "mid-charge macOS waits for the next percent")
        #expect(run(w, from: &t, minutes: 15, limit: 75, reports: 80, percent: 61, mA: 2000) == .watching)
        #expect(run(w, from: &t, minutes: 1, limit: 75, reports: 80, percent: 61, mA: 2000) == .notKept("the limit is set to 75%, but macOS reports 80%"))
        let none = LimitTrialWatch(needsChange: false); t = 0
        #expect(run(none, from: &t, minutes: 20, limit: 80, reports: nil, percent: 90, mA: 0) == .notKept("the limit is set to 80%, but macOS reports none"))
    }

    /// As on 2026-12-28: a busy Mac took the limit back within 9 minutes. That's late, not lost.
    @Test func aLimitTakenLateIsFine() {
        let w = LimitTrialWatch(needsChange: false); var t = 0.0
        #expect(run(w, from: &t, minutes: 10, limit: 80, reports: 90, percent: 84, mA: 0) == .watching)
        #expect(run(w, from: &t, minutes: 6, limit: 80, reports: 80, percent: 84, mA: 0) == .kept("macOS held 80% in ordinary use after a macOS update"))
    }

    /// macOS charges past its limit every few weeks on purpose, so once isn't a fault; twice is.
    @Test func chargingPastTheLimitCountsTheSecondTime() {
        let w = LimitTrialWatch(needsChange: false); var t = 0.0
        #expect(run(w, from: &t, minutes: 120, limit: 80, reports: 80, percent: 90, mA: 2000) == .watching, "one long stretch counts once")
        w.cannotSee()
        #expect(run(w, from: &t, minutes: 30, limit: 80, reports: 80, percent: 95, mA: 2000) == .watching, "still the same full charge")
        #expect(run(w, from: &t, minutes: 1, limit: 80, reports: 80, percent: 60, mA: 2000) == .watching)
        #expect(run(w, from: &t, minutes: 11, limit: 80, reports: 80, percent: 84, mA: 2000) == .notKept("macOS charged past the 80% limit twice"))
    }

    /// Lifted for a Top up, switched off, or not readable: nothing to judge.
    @Test func nothingIsJudgedWithoutALimit() {
        for limit in [nil, 100] as [Int?] {
            let w = LimitTrialWatch(needsChange: false); var t = 0.0
            #expect(run(w, from: &t, minutes: 120, limit: limit, reports: nil, percent: 90, mA: 2000) == .watching)
        }
        let w = LimitTrialWatch(needsChange: false)
        for i in 0..<120 {
            #expect(w.look(.init(limitOn: 80, reported: SystemChargeLimit(.unknown("x")), percent: 80, amperageMA: 0, inputW: { 5 }, at: t0 + Double(i) * 60)) == .watching)
        }
    }
}

@Suite("The limit on trial: in the helper")
struct LimitTrialHelperTests {
    let old = "Mac16,7 macOS 26C10", here = "Mac16,7 macOS 26C62"
    private func record(_ r: CheckResultKind, _ stamp: String, detail: String? = nil, off: Bool = false) -> CheckRecord {
        CheckRecord(feature: .macOSChargeLimit, result: r, detail: detail, stamp: stamp, checkVersion: 1, helperSource: "test", finishedAt: t0, switchedOffByYou: off)
    }

    @Test func whenItStarts() {
        func due(_ p: WritePolicy?, _ r: CheckRecord?) -> Bool? { SetupCheckRunner.trialDue(policy: p, record: r, stamp: here) }
        func on(_ stamp: String?, version: Int = 1) -> WritePolicy {
            WritePolicy(macOSChargeLimit: true, verifiedOn: stamp.map { [limitName: $0] } ?? [:], checkVersions: [limitName: version])
        }
        #expect(due(nil, nil) == false, "a new install")
        #expect(due(WritePolicy(powerMode: true), nil) == false)
        #expect(due(on(old), record(.passed, old)) == true, "a macOS update")
        #expect(due(on("Mac15,3 macOS 26C62"), record(.passed, "Mac15,3 macOS 26C62")) == false, "moved from another Mac: a first setup")
        #expect(due(WritePolicy(), record(.refused, here, detail: "plug in the charger first")) == false, "never got to run")
        #expect(due(WritePolicy(), record(.stopped, here, detail: "the Mac went to sleep")) == false)

        #expect(due(on(here), record(.passed, here)) == nil, "passed here")
        #expect(due(WritePolicy(), record(.passed, here)) == nil, "passed, and off since")
        #expect(due(WritePolicy(verifiedOn: [limitName: old]), record(.failed, here)) == nil, "failed here")
        #expect(due(WritePolicy(verifiedOn: [limitName: old]), record(.failed, old)) == nil, "failed before the update")
        #expect(due(WritePolicy(), record(.passed, old)) == nil, "off before the update")
        #expect(due(WritePolicy(), record(.refused, here, detail: CheckRecord.limitNotKept)) == nil)
        #expect(due(WritePolicy(), record(.stopped, here, detail: CheckRecord.stoppedByYou)) == nil)
        #expect(due(on(old), record(.passed, old, off: true)) == nil)
        #expect(due(on(old, version: 2), record(.passed, old)) == nil, "its check has changed since")
        var trying = on(nil)
        trying.trial[limitName] = .init(stamp: here, since: 1, passedBefore: false)
        #expect(due(trying, nil) == nil, "already on trial: its days go on")
        #expect(SetupCheckRunner.trialDue(policy: trying, record: nil, stamp: "Mac16,7 macOS 26C91") == false, "macOS updated during a first trial")
    }

    /// The policy file: a trial counts on its own build only, and only for macOS's limit.
    @Test func theFileKeepsATrialToItsBuildAndToTheLimit() throws {
        var p = WritePolicy(adapterControl: true, macOSChargeLimit: true, verifiedOn: [limitName: old])
        p.trial = [limitName: .init(stamp: here, since: 1, passedBefore: true), "adapterControl": .init(stamp: here, since: 1, passedBefore: true)]
        let data = try JSONEncoder().encode(p)
        func load(_ build: String) -> (WritePolicy, String) { WritePolicy.load(data: data, ownerUID: 0, mode: 0o644, identity: MachineIdentity(model: "Mac16,7", osBuild: build)) }
        let (now, note) = load("26C62")
        #expect(now.macOSChargeLimit && !now.adapterControl, "never the charger switch")
        #expect(note.contains("On before its check has passed here, while the helper confirms it in use: macOSChargeLimit."))
        #expect(!load("26C91").0.anyEnabled)
        #expect(!WritePolicy.load(data: data, ownerUID: 501, mode: 0o644, identity: MachineIdentity(model: "Mac16,7", osBuild: "26C62")).0.anyEnabled)
    }

    /// A helper with a battery to look at; ticks the watchdog as the daemon does.
    private final class Rig {
        let setup: SetupRig
        let prefs: FakeMacOSLimit
        var percent = 80, mA = 0, plugged = true
        var outcome = SetupCheckOutcome.passed(evidence: "checked")
        var svc: HelperService!
        private var clock = Date(timeIntervalSinceReferenceDate: 5_000)

        init(consent: [SetupFeature]? = SetupFeature.allCases, prefs: FakeMacOSLimit = FakeMacOSLimit(state: 1, limit: 80), _ earlier: (SetupStore) throws -> Void = { _ in }) rethrows {
            setup = SetupRig(consent: consent)
            self.prefs = prefs
            setup.checks[.macOSChargeLimit] = { [unowned self] _, _ in outcome }
            try earlier(setup.store)
            start()
        }
        func start() {
            svc = setup.service(prefs: prefs, readLimit: { [unowned self] in prefs.limitReading },
                                readBattery: { [unowned self] in BatterySnapshot(percent: percent, isPluggedIn: plugged, isCharging: mA >= 100, amperageMA: mA, gaugeUpdatedAt: 0) },
                                inputPower: { 30 })
            svc.start()
        }
        func minutes(_ n: Int) {
            for _ in 0..<(n * 4) {
                clock += 15
                setup.now += 15
                svc.watchdogTick(now: clock)
            }
        }
        func ask(_ c: HelperRequest.Command, _ percent: Int? = nil) -> HelperResponse {
            svc.process(HelperRequest(command: c, macOSLimit: percent, setupFeature: c == .runCheck || c == .switchOff ? .macOSChargeLimit : nil), now: clock)
        }
        var on: Bool { ask(.status).policy?.macOSChargeLimit == true }
        var record: CheckRecord? { setup.store.record(.macOSChargeLimit) }
    }

    @Test func aNewInstallWorksAtOnceAndIsConfirmedInUse() throws {
        let rig = try Rig()
        #expect(rig.on && !rig.ask(.status).policy!.adapterControl)
        #expect(rig.record == nil && rig.setup.policyOnDisk?.trial[limitName]?.passedBefore == false)
        #expect(rig.ask(.setMacOSLimit, 75).ok)
        rig.percent = 75
        rig.minutes(10)
        #expect(rig.on && rig.record?.result == .passed && rig.record?.detail == CheckRecord.confirmedInUse && rig.record?.stamp == here)
        let p = rig.setup.policyOnDisk
        #expect(p?.verifiedOn[limitName] == here && p?.trial.isEmpty == true)
        #expect(p?.evidence[limitName]?.hasPrefix("macOS took a limit Plateau set, and held 75% in ordinary use 20") == true)
        #expect(rig.prefs.values.limit == 75, "nothing changed to find out")
        #expect(rig.prefs.writes.count == 1)
    }

    /// The 2026-12-28 morning: a macOS update, and the limit went off. The person sets one again from Plateau.
    @Test func afterAnUpdateWithTheLimitOffOneCanBeSetAtOnce() throws {
        let rig = try Rig(prefs: FakeMacOSLimit(state: 2, limit: 85)) {
            try $0.enable(.macOSChargeLimit, evidence: "checked", stamp: old)
            try $0.save(record(.passed, old))
        }
        #expect(rig.on && rig.setup.policyOnDisk?.trial[limitName]?.passedBefore == true)
        #expect(rig.setup.policyOnDisk?.verifiedOn[limitName] == old, "not a pass on this build")
        rig.minutes(30)
        #expect(rig.record?.stamp == old, "nothing to judge while it's off")
        #expect(rig.ask(.setMacOSLimit, 80).ok)
        rig.minutes(10)
        #expect(rig.record?.stamp == here && rig.record?.result == .passed)
    }

    @Test func aLimitMacOSIgnoresIsSwitchedOffAndChecked() throws {
        let rig = try Rig()
        rig.prefs.powerAgentFollows = false
        #expect(rig.ask(.setMacOSLimit, 75).ok)
        rig.minutes(20)
        #expect(!rig.on && rig.record?.result == .refused && rig.record?.detail == CheckRecord.limitNotKept)
        #expect(rig.record?.lines.last == "the limit is set to 75%, but macOS reports 80%")
        #expect(!rig.ask(.setMacOSLimit, 70).ok)
        #expect(SetupScheduler.needsCheck(rig.record, stamp: here), "its check runs by itself")
        rig.start()
        #expect(!rig.on, "a restart of the helper doesn't begin another trial")
        #expect(rig.ask(.runCheck).ok && rig.on, "a pass switches it on again")
    }

    /// The trial's days don't start over with the helper.
    @Test func aRestartKeepsTheTrial() throws {
        let rig = try Rig()
        let since = rig.setup.policyOnDisk?.trial[limitName]?.since
        rig.setup.now += 86_400
        rig.start()
        #expect(rig.on && since != nil && rig.setup.policyOnDisk?.trial[limitName]?.since == since)
    }

    @Test func consentAndTheOtherWaysItEnds() throws {
        #expect(try !Rig(consent: nil).on)
        #expect(try !Rig(consent: [.powerMode]).on)
        let off = try Rig()
        #expect(off.ask(.switchOff).ok && !off.on)
        off.start()
        #expect(!off.on, "switched off by the person stays off")
        let checked = try Rig()
        #expect(checked.ask(.runCheck).ok && checked.on)
        #expect(checked.setup.policyOnDisk?.trial.isEmpty == true && checked.record?.detail == nil)
        let refused = try Rig()
        refused.outcome = .refused("plug in the charger first")
        #expect(refused.ask(.runCheck).ok && refused.on, "a check that didn't get to run changes nothing")
        refused.minutes(1)
        #expect(refused.setup.policyOnDisk?.trial[limitName] != nil)
        let failed = try Rig()
        failed.outcome = .failed("the battery never charged")
        #expect(failed.ask(.runCheck).ok && !failed.on)
        failed.start()
        #expect(!failed.on && failed.record?.result == .failed, "a failure ends the trial for good")
    }

    /// With the charger out, or switched off by Plateau, macOS's limit isn't at work.
    @Test func unpluggedNothingIsJudged() throws {
        let rig = try Rig()
        rig.prefs.powerAgentFollows = false
        #expect(rig.ask(.setMacOSLimit, 75).ok)
        rig.plugged = false
        rig.minutes(60)
        #expect(rig.on && rig.record == nil)
    }
}

@Suite("The limit on trial: in the app")
@MainActor
struct LimitTrialAppTests {
    private let here = MachineIdentity.current.stamp
    private var older: String { here.components(separatedBy: " macOS ")[0] + " macOS 1A1" }

    private func launch(passedBefore: Bool, since: TimeInterval = 0, limit: Int? = 80, record: CheckRecord? = nil, on: Bool = true,
                        percent: Int = 80) -> (FakeMac, AppModel) {
        var policy = WritePolicy(adapterControl: true, macOSChargeLimit: on, verifiedOn: ["adapterControl": here])
        if passedBefore { policy.verifiedOn[limitName] = older }
        if on { policy.trial[limitName] = .init(stamp: here, since: FakeMac().now.timeIntervalSince1970 - since, passedBefore: passedBefore) }
        let mac = FakeMac(policy: policy)
        mac.installed = true
        mac.level.percent = percent
        func passed(_ f: SetupFeature, _ stamp: String) -> CheckRecord {
            CheckRecord(feature: f, result: .passed, stamp: stamp, checkVersion: f.checkVersion, helperSource: "test", finishedAt: t0)
        }
        mac.setupStatus = SetupStatus(features: SetupFeature.allCases.map { f in
            SetupFeatureState(feature: f, consented: true, record: f != .macOSChargeLimit ? passed(f, here) : record ?? (passedBefore ? passed(f, older) : nil))
        })
        let m = mac.launch { $0.readSystemLimit = { SystemChargeLimit(limit.map { .limits([.init(soc: $0, reason: "manualChargeLimit", terminated: false)]) } ?? .none) } }
        mac.run(300, model: m)
        return (mac, m)
    }
    private func asked(_ mac: FakeMac) -> [SetupFeature] { mac.setupRequests.filter { $0.command == .runCheck }.compactMap(\.setupFeature) }

    @Test func afterAnUpdateTheLimitStaysAndOneLineSaysSo() {
        let (mac, m) = launch(passedBefore: true)
        #expect(m.canSetMacOSLimit && m.canUse(.topUp))
        #expect(m.macOSUpdateNotice == nil, "no checklist")
        #expect(m.limitTrialNote == LimitTrialNote(title: "macOS was updated", message: "Your limit stays on while Plateau confirms it in the background.", checkNowWaits: nil, inPopover: true))
        #expect(asked(mac).isEmpty, "the full check isn't run")
    }

    @Test func afterAnInstallOnlyTheDashboardSaysSo() {
        let (mac, m) = launch(passedBefore: false, percent: 60)
        #expect(m.canSetMacOSLimit && m.limitTrialNote?.inPopover == false && m.limitTrialNote?.title == "Your limit is ready")
        #expect(m.limitTrialNote?.checkNowWaits == "Check now is available when the battery is between 77% and 85%.")
        #expect(asked(mac).isEmpty)
    }

    @Test func withTheLimitOffItSaysHowToTurnItOn() {
        let (mac, m) = launch(passedBefore: true, limit: nil)
        #expect(m.limitControlEditable)
        #expect(m.limitTrialNote == LimitTrialNote(title: "Charge limit is off", message: "Choose a limit in Plateau to turn it on.", offersCheck: false,
                                                   symbol: "minus.circle", inPopover: true))
        let (mac2, late) = launch(passedBefore: true, since: 20 * 86_400, limit: nil)
        #expect(late.limitTrialNote?.title == "Charge limit is off" && late.limitOverdueNotice == nil, "nor overdue: there's nothing on to confirm")
        withExtendedLifetime((mac, mac2)) {}
    }

    /// After 15 days the limit stays on, and Plateau runs the check itself.
    @Test func after15DaysTheCheckRunsByItself() {
        let day = 86_400.0
        let (early, e) = launch(passedBefore: false, since: 14 * day)
        #expect(e.limitOverdueNotice == nil && asked(early).isEmpty)
        let (mac, m) = launch(passedBefore: false, since: 15 * day)
        #expect(m.canSetMacOSLimit && m.macOSUpdateNotice == nil)
        #expect(m.limitTrialNote?.title == "Your limit is on" && m.limitTrialNote?.inPopover == true, "the popover's one line")
        #expect(m.limitOverdueNotice?.action == .checkNow(.macOSChargeLimit), "the dashboard's list")
        #expect(m.limitOverdueNotice?.timing.hasPrefix("Starts by itself within 2 to 3 minutes, or click Check now.") == true)
        #expect(asked(mac) == [.macOSChargeLimit])
    }

    @Test func aLimitNotKeptIsSaidAndCheckedByItself() {
        let r = CheckRecord(feature: .macOSChargeLimit, result: .refused, detail: CheckRecord.limitNotKept, stamp: here, checkVersion: 1, helperSource: "test", finishedAt: t0)
        for before in [true, false] {
            let (mac, m) = launch(passedBefore: before, record: r, on: false)
            #expect(!m.canSetMacOSLimit && m.limitTrialNote == nil)
            let n = m.macOSUpdateNotice
            #expect(n?.title == "macOS didn't keep your limit" && n?.action == .batterySettings && n?.popoverWords != nil)
            #expect(n?.message == "macOS now shows a limit of 80%. You can change it in Battery Settings. Plateau will check by itself whether it can set it again.")
            #expect(n?.stepDone == true && !m.updateNoticeAsksForChargeLimit)
            #expect(asked(mac) == [.macOSChargeLimit])
        }
        let (mac, m) = launch(passedBefore: true, limit: nil, record: r, on: false)
        #expect(m.macOSUpdateNotice?.message == "Set Charge Limit to 90% or lower in Battery Settings. Plateau will check by itself whether it can set it again.")
        #expect(m.updateNoticeAsksForChargeLimit)
        withExtendedLifetime(mac) {}
    }

    @Test func rowsAndNotifications() {
        func words(_ r: CheckRecord?, _ trial: WritePolicy.Trial?, overdue: Bool = false, checkNow: String? = nil) -> String {
            SetupRow.words(SetupFeatureState(feature: .macOSChargeLimit, consented: true, record: r), running: nil, waiting: "Waiting: plug in the charger", now: t0,
                           stamp: here, trial: trial, overdue: overdue, checkNow: checkNow)
        }
        #expect(words(nil, .init(stamp: here, since: 0, passedBefore: false)) == "On. Plateau confirms it in the background as you use it")
        #expect(words(nil, .init(stamp: here, since: 0, passedBefore: true)) == "On. macOS was updated, so Plateau confirms it in the background")
        #expect(words(nil, .init(stamp: here, since: 0, passedBefore: true), overdue: true, checkNow: SetupScheduler.Wait.charger.checkNowWords)
                == "On. Plateau will run its check by itself. Check now is available once the charger is plugged in.")
        #expect(words(nil, nil) == "Waiting: plug in the charger")

        func status(_ r: CheckRecord?) -> SetupStatus { SetupStatus(features: [SetupFeatureState(feature: .macOSChargeLimit, consented: true, record: r)]) }
        func news(_ result: CheckResultKind, _ detail: String?) -> [String] {
            SetupNotices.news(from: status(nil), to: status(CheckRecord(feature: .macOSChargeLimit, result: result, detail: detail, stamp: here, checkVersion: 1,
                                                                        helperSource: "test", finishedAt: t0))).map(\.body)
        }
        #expect(news(.passed, CheckRecord.confirmedInUse) == [], "it was on already")
        #expect(news(.passed, nil).count == 1)
        #expect(news(.refused, CheckRecord.limitNotKept) == [SetupNotices.limitNotKept])
        #expect(news(.refused, "plug in the charger first") == [])
    }
}
