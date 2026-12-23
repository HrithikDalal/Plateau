import Foundation
import Testing

extension FakeMac {
    /// The last setup request other than a status poll (a command is followed by a refresh).
    var lastSetupCommand: HelperRequest? { setupRequests.last { $0.command != .checkStatus } }
}

/// The app on the helper's real setup code: a `SetupRig` stamped as this Mac (runner, store and service
/// in a temp folder) answers the app's requests, the battery reads plugged in at `percent`, and
/// notifications are caught. `setUp` adds records or changes checks before the runner is made.
/// `macOSLimit`: macOS's limit preferences, which the helper writes and the app reads (unless
/// `limitReadFails`).
@MainActor
final class SetupAppRig {
    let rig = SetupRig(consent: SetupFeature.allCases, identity: .current)
    let notes = FakeNotificationPort()
    var percent = 80
    let macOSLimit: FakeMacOSLimit?
    var limitReadFails = false
    private(set) var requests: [HelperRequest] = []
    private var service: HelperService!
    private var lastWatchdog = Date.distantPast

    init(macOSLimit: FakeMacOSLimit? = nil, _ setUp: (SetupRig) throws -> Void = { _ in }) rethrows {
        self.macOSLimit = macOSLimit
        for f in SetupFeature.allCases { rig.passing(f) }
        try setUp(rig)
        lastWatchdog = rig.now
        service = rig.service(prefs: macOSLimit)
        rig.controller?.reloadPolicy()
    }

    /// Plateau opens (again).
    func launch() -> AppModel {
        var hooks = AppHooks(probe: HardwareProber.probe(smc: rig.smc),
                             readBattery: { [unowned self] at in
                                 BatterySnapshot(timestamp: at, percent: percent, isPluggedIn: true, isCharging: false, temperatureC: 30) },
                             helperInstalled: { true },
                             sendToHelper: { [unowned self] req, done in
                                 requests.append(req)
                                 done(.success(service.process(req, now: rig.now)))
                             },
                             now: { [unowned self] in rig.now },
                             notifier: notes)
        if let prefs = macOSLimit {
            hooks.readSystemLimit = { [unowned self] in
                limitReadFails ? SystemChargeLimit(.unknown("pmset printed nothing")) : prefs.limitReading
            }
        }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return model
    }

    /// Advances the clock in 5 s ticks, with the helper's 15 s watchdog; `check` runs after each tick.
    func run(_ seconds: TimeInterval, _ model: AppModel, check: () -> Void = {}) {
        let end = rig.now + seconds
        while rig.now < end {
            rig.now += 5
            while rig.now.timeIntervalSince(lastWatchdog) >= 15 {
                lastWatchdog += 15
                service.watchdogTick(now: lastWatchdog)
            }
            model.tick()
            check()
        }
    }

    var checksAsked: [SetupFeature] { requests.filter { $0.command == .runCheck }.compactMap(\.setupFeature) }
}

@Suite("App: setup checks through the helper")
@MainActor
struct SetupAppTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        return model
    }

    func passed(_ f: SetupFeature, at: Date) -> SetupFeatureState {
        SetupFeatureState(feature: f, consented: true,
                          record: CheckRecord(feature: f, result: .passed, stamp: "Mac16,7 macOS 26C62", checkVersion: 1,
                                              helperSource: "test", finishedAt: at))
    }

    func checking(_ f: SetupFeature, _ mac: FakeMac) -> SetupStatus {
        SetupStatus(running: RunningCheck(feature: f, startedAt: mac.now, lines: ["baseline"]),
                    features: SetupFeature.allCases.map { SetupFeatureState(feature: $0, consented: true) })
    }

    /// Final review: quitting mid-check stops the check now, rather than leaving it to run unseen until
    /// the helper's heartbeat runs out.
    @Test func quittingStopsTheCheck() async {
        let mac = FakeMac()
        mac.setupStatus = checking(.adapterControl, mac)
        let model = start(mac)
        mac.run(40, model: model)
        await drainMain()
        #expect(model.setupCheckRunning == .adapterControl)
        model.shutdown()
        await drainMain()
        #expect(mac.setupRequests.contains { $0.command == .stopCheck && $0.appQuitting == true })
    }

    /// Quitting Plateau (logging out, restarting the Mac) during a check still stops it at once, but as cut
    /// short, not as stopped by the person (Review Focus 2): it runs again by itself the next time Plateau
    /// runs. Recorded as the person's Stop, it was never asked for again and its row said "you stopped it".
    @Test func aCheckCutShortByQuittingRunsAgainAfterTheNextLaunch() async throws {
        let app = try SetupAppRig { rig in
            for f in SetupFeature.allCases where f != .powerMode { try rig.passedEarlier(f) }
            rig.checks[.powerMode] = { stop, _ in stop.reason.map { .stopped($0) } ?? .passed(evidence: "checked") }
            rig.deferStart = true
        }
        let model = app.launch()
        app.run(130, model)
        #expect(app.checksAsked == [.powerMode] && model.setupCheckRunning == .powerMode)
        model.shutdown()
        await drainMain()
        app.rig.pending.removeFirst()()                      // the check sees the stop, restores and ends
        let record = app.rig.store.record(.powerMode)
        #expect(record?.result == .stopped && record?.detail != CheckRecord.stoppedByYou, "\(record?.detail ?? "no record")")
        // Plateau opens again the next day.
        app.rig.now += 20 * 3600
        app.rig.deferStart = false
        let again = app.launch()
        app.run(300, again)
        await drainMain()
        #expect(app.checksAsked == [.powerMode, .powerMode])
        #expect(app.rig.store.record(.powerMode)?.result == .passed)
    }

    @Test func statusArrivesWithThePoll() async {
        let mac = FakeMac()
        mac.setupStatus = SetupStatus(features: [passed(.adapterControl, at: mac.now)])
        let model = start(mac)
        mac.run(40, model: model)
        await drainMain()
        #expect(mac.setupRequests.contains { $0.command == .checkStatus })
        #expect(model.setup == mac.setupStatus)
        #expect(model.setupCheckRunning == nil)
    }

    @Test func aHelperWithoutSetupChecksLeavesItEmpty() async {
        let mac = FakeMac()
        let model = start(mac)
        mac.run(40, model: model)
        await drainMain()
        #expect(model.setup == nil)
        #expect(model.helperProblem(now: mac.now) == nil, "not a problem with the helper")
    }

    @Test func noDischargeWhileChecking() async {
        let mac = FakeMac()
        mac.level.percent = 70
        mac.setupStatus = checking(.adapterControl, mac)
        let model = start(mac)
        mac.run(40, model: model)
        await drainMain()
        #expect(model.setupCheckRunning == .adapterControl)
        let why = model.dischargeRefusal(to: 40)
        #expect(why == model.helperBusy?.full && why != nil)
        #expect(model.helperBusy?.short == "Checking")
        let applies = mac.sent.filter { $0 == .apply }.count
        model.startDischarge(to: 40)
        mac.run(40, model: model)
        #expect(!mac.chargerOff)
        #expect(mac.sent.filter { $0 == .apply }.count == applies, "nothing the helper would refuse is sent")
    }

    @Test func pollsQuicklyWhileChecking() async {
        let mac = FakeMac()
        mac.setupStatus = checking(.macOSChargeLimit, mac)
        let model = start(mac)
        mac.run(40, model: model)
        await drainMain()
        let before = mac.setupRequests.count
        mac.run(30, model: model)
        #expect(mac.setupRequests.count - before >= 5, "about every 5 s, which is also the helper's sign the app is there")
    }

    @Test func noLostContactWarningWhileChecking() async {
        let mac = FakeMac()
        mac.setupStatus = checking(.adapterControl, mac)
        let model = start(mac)
        mac.run(40, model: model)
        await drainMain()
        mac.helperDown = true
        mac.run(120, model: model)
        #expect(model.helperProblem(now: mac.now) == nil)
    }

    @Test func stopSendsStopCheck() async {
        let mac = FakeMac()
        mac.setupStatus = checking(.adapterControl, mac)
        let model = start(mac)
        model.stopCheck()
        #expect(mac.lastSetupCommand?.command == .stopCheck)
        #expect(mac.lastSetupCommand?.appQuitting == nil, "the person's Stop")
    }

    @Test func switchOffSendsSwitchOff() async {
        let mac = FakeMac()
        mac.setupStatus = SetupStatus(features: [passed(.adapterControl, at: mac.now)])
        let model = start(mac)
        model.switchOff(.adapterControl)
        #expect(mac.lastSetupCommand?.command == .switchOff)
        #expect(mac.lastSetupCommand?.setupFeature == .adapterControl)
    }

    @Test func requestCheckSendsItsRequest() async {
        let mac = FakeMac()
        mac.setupStatus = SetupStatus()
        let model = start(mac)
        model.requestCheck(.powerMode)
        #expect(mac.lastSetupCommand?.command == .runCheck && mac.lastSetupCommand?.setupFeature == .powerMode)
    }

    @Test func theAppAsksForTheNextCheckOnItsOwn() async {
        let mac = FakeMac()
        mac.setupStatus = SetupStatus(features: SetupFeature.allCases.map { SetupFeatureState(feature: $0, consented: true) })
        let model = start(mac)
        mac.run(60, model: model)
        await drainMain()
        #expect(!mac.setupRequests.contains { $0.command == .runCheck }, "conditions must hold for two minutes first")
        mac.run(120, model: model)
        await drainMain()
        let asked = mac.setupRequests.filter { $0.command == .runCheck }
        #expect(asked.first?.setupFeature == .powerMetrics)
        #expect(model.lastActionMessage == nil, "a check the app started by itself isn't announced as an action")
    }

    @Test func noCheckIsAskedForDuringADischarge() async {
        let mac = FakeMac()
        mac.level.percent = 70
        mac.setupStatus = SetupStatus(features: SetupFeature.allCases.map { SetupFeatureState(feature: $0, consented: true) })
        let model = start(mac)
        model.startDischarge(to: 40)
        mac.run(300, model: model)
        await drainMain()
        #expect(!mac.setupRequests.contains { $0.command == .runCheck })
    }

    /// A pass by the current check, on this Mac's macOS build unless `stamp` says otherwise.
    func passedHere(_ f: SetupFeature, stamp: String = AppModel.machineStamp) -> SetupFeatureState {
        SetupFeatureState(feature: f, consented: true,
                          record: CheckRecord(feature: f, result: .passed, stamp: stamp, checkVersion: f.checkVersion,
                                              helperSource: "test", finishedAt: Date(timeIntervalSince1970: 1_800_000_000)))
    }

    /// A discharge saved before a macOS update comes back with Plateau, but every switch is off until its
    /// check passes again, so it can't run. It used to hold back the very checks that would let it run,
    /// and every row said "checking again" for good. It now waits for them instead, and runs once the
    /// charger check has passed.
    @Test func aDischargeThatCantRunDoesntHoldTheChecksBack() async {
        let mac = FakeMac(policy: WritePolicy())
        mac.level.percent = 90
        mac.setupStatus = SetupStatus(features: SetupFeature.allCases.map { passedHere($0, stamp: "Mac16,7 macOS 26B1") })
        let model = start(mac)
        model.controller.manualDischargeTarget = 60
        mac.run(300, model: model)
        await drainMain()
        #expect(model.controller.manualDischargeTarget == 60 && !mac.chargerOff, "wanted, and not running")
        let asked = mac.setupRequests.filter { $0.command == .runCheck }.compactMap(\.setupFeature)
        #expect(asked == [.powerMetrics, .powerMode, .adapterControl], "\(asked)")
    }

    /// The same for a calibration where macOS holds the limit and only the limit check is left: its charge
    /// step can't reach 100% until that check passes, so it mustn't hold that check back.
    @Test func aCalibrationThatCantChargeToFullDoesntHoldTheLimitCheckBack() async {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true), macOSLimit: prefs)
        mac.level.percent = 80
        mac.setupStatus = SetupStatus(features: [passedHere(.powerMetrics), passedHere(.powerMode), passedHere(.adapterControl),
                                                 passedHere(.macOSChargeLimit, stamp: "Mac16,7 macOS 26B1")])
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.controller.startCalibration(now: mac.now)
        mac.run(300, model: model)
        await drainMain()
        #expect(model.controller.calibration?.phase == .chargeToFull && !model.canSetMacOSLimit)
        let asked = mac.setupRequests.filter { $0.command == .runCheck }.compactMap(\.setupFeature)
        #expect(asked == [.macOSChargeLimit], "\(asked)")
    }

    /// A calibration that lifted macOS's limit before a macOS update keeps it lifted, but can't run until the
    /// charger check passes again. Checks wait while macOS's limit is lifted, but not this one: it's what
    /// the calibration is waiting for.
    @Test func aLiftKeptForACalibrationThatCantRunDoesntHoldItsCheckBack() async {
        let prefs = FakeMacOSLimit(state: 1, limit: 100)
        let mac = FakeMac(policy: WritePolicy(macOSChargeLimit: true), macOSLimit: prefs)
        mac.level.percent = 80
        mac.setupStatus = SetupStatus(features: [passedHere(.powerMetrics), passedHere(.powerMode),
                                                 passedHere(.adapterControl, stamp: "Mac16,7 macOS 26B1"),
                                                 passedHere(.macOSChargeLimit)])
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.controller.startCalibration(now: mac.now)
        model.controller.macOSLimitLiftedFrom = 80
        mac.run(300, model: model)
        await drainMain()
        #expect(model.canSetMacOSLimit && !model.canUse(.calibration) && model.controller.macOSLimitLiftedFrom == 80)
        let asked = mac.setupRequests.filter { $0.command == .runCheck }.compactMap(\.setupFeature)
        #expect(asked == [.adapterControl], "\(asked)")
    }

    /// A calibration (or Top up) waiting for the limit check lifts macOS's limit the moment that check
    /// passes, keeping the limit it found to put back afterwards. The app's last reading could be the
    /// check's raised limit, read while it ran: Plateau would then put back 90% where the person had 80%.
    /// So it reads the limit again as the check ends, and waits for that reading (in the app it lands a
    /// moment later; here the first read after the check can fail instead).
    @Test(arguments: [false, true])
    func aLiftRightAfterTheLimitCheckKeepsThePersonsLimit(firstReadFails: Bool) async throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let app = try SetupAppRig(macOSLimit: prefs) { rig in
            for f in SetupFeature.allCases where f != .macOSChargeLimit { try rig.passedEarlier(f) }
            rig.checks[.macOSChargeLimit] = { _, _ in
                prefs.values = MCLValues(featureState: 1, limit: 80); prefs.notifyChanged()   // put back as found
                return .passed(evidence: "limit-on form")
            }
            rig.deferStart = true
        }
        let model = app.launch()
        model.controller.startCalibration(now: app.rig.now)
        app.run(130, model)
        #expect(model.setupCheckRunning == .macOSChargeLimit)
        prefs.values = MCLValues(featureState: 1, limit: 90); prefs.notifyChanged()       // the check raises it 10 points
        app.run(120, model)
        #expect(model.systemLimit?.effectiveLimit == 90, "read while the check ran")
        app.limitReadFails = firstReadFails
        app.rig.pending.removeFirst()()                                                     // passed, 80% back
        app.run(10, model)
        #expect(model.canSetMacOSLimit)
        if firstReadFails {
            #expect(model.controller.macOSLimitLiftedFrom == nil, "not on the reading from during the check")
            app.limitReadFails = false
            app.run(70, model)
        }
        #expect(model.controller.macOSLimitLiftedFrom == 80)
        #expect(prefs.values.limit == 100, "lifted for the calibration")
    }

    /// While a check runs the helper changes nothing else, macOS's limit included. A check started while
    /// Top up has that limit lifted to 100% would hold off putting it back: quitting during the check left
    /// it at 100% until Plateau next ran. "Check again" waits, and says why.
    @Test func aCheckWaitsWhileTopUpHasMacOSsLimitLifted() async throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let app = try SetupAppRig(macOSLimit: prefs) { rig in
            for f in SetupFeature.allCases { try rig.passedEarlier(f) }
            rig.deferStart = true
        }
        let model = app.launch()
        app.run(10, model)
        model.toggleTopUp()
        app.run(10, model)
        #expect(prefs.values.limit == 100 && model.controller.macOSLimitLiftedFrom == 80, "lifted for Top up")
        model.requestCheck(.powerMetrics)
        #expect(app.rig.runner.running == nil)
        #expect(model.lastActionMessage == AppModel.checkWaitsForMacOSLimit)
        model.shutdown()
        #expect(prefs.values.limit == 80, "put back as Plateau quits")
    }

    /// The same once Top up is done: until macOS's limit is back, no check is offered either.
    @Test func noCheckIsOfferedWhileMacOSsLimitWaitsToBePutBack() async throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let app = try SetupAppRig(macOSLimit: prefs) { rig in
            for f in SetupFeature.allCases where f != .powerMode { try rig.passedEarlier(f) }
            rig.deferStart = true
        }
        let model = app.launch()
        app.run(10, model)
        model.toggleTopUp()
        app.run(130, model)
        #expect(prefs.values.limit == 100 && app.checksAsked.isEmpty, "Top up holds the power-mode check back")
        app.limitReadFails = true                  // the put-back waits for a reading of macOS's limit
        model.toggleTopUp()
        app.run(10, model)
        #expect(model.controller.macOSLimitLiftedFrom == 80)
        #expect(app.checksAsked.isEmpty)
        model.shutdown()
        #expect(prefs.values.limit == 80, "put back as Plateau quits")
    }

    /// An automatic discharge (or a heat pause) has the charger off too: the helper would refuse a check
    /// then, and the refused check would wait an hour.
    @Test func noCheckIsAskedForDuringAnAutomaticDischarge() async {
        let mac = FakeMac()
        mac.level.percent = 95
        mac.setupStatus = SetupStatus(features: SetupFeature.allCases.map { SetupFeatureState(feature: $0, consented: true) })
        let model = start(mac)
        model.settings.chargeLimit = 80
        model.settings.automaticDischarge = true
        mac.run(300, model: model)
        await drainMain()
        #expect(model.chargerHeldOff, "the discharge is running")
        #expect(!mac.setupRequests.contains { $0.command == .runCheck })
    }

    @Test func aRefusedCheckSaysWhy() async {
        let mac = FakeMac()
        let model = start(mac)
        model.requestCheck(.powerMode)
        #expect(model.lastActionMessage == HelperService.setupUnavailable)
    }

    /// A check that ends between two of the app's requests is seen by a status poll. The poll must bring
    /// the policy the pass wrote: otherwise, for up to 30 s, the row beside the "is on" notification said
    /// "Off: check it again to switch it on", and its button was refused ("started less than an hour ago").
    @Test func aPassSeenByAStatusPollSwitchesTheFeatureOnInTheAppAtOnce() async throws {
        let app = try SetupAppRig { rig in
            for f in SetupFeature.allCases where f != .powerMode { try rig.passedEarlier(f) }
            rig.deferStart = true
        }
        let model = app.launch()
        app.run(40, model)
        model.requestCheck(.powerMode)
        #expect(model.setupCheckRunning == .powerMode)
        app.rig.pending.removeFirst()()                      // the check's thread finishes: passed
        var stale: [Date] = []
        var wordsWithTheNotice: String?
        app.run(60, model) {
            guard let s = model.setup?.state(.powerMode) else { return }
            if s.record?.result == .passed, !model.policy.allows(.powerMode) { stale.append(app.rig.now) }
            if wordsWithTheNotice == nil, !app.notes.posted.isEmpty {
                wordsWithTheNotice = SetupRow.words(s, running: model.setup?.running, waiting: nil, now: app.rig.now,
                                                    on: model.policy.allows(.powerMode))
            }
        }
        await drainMain()
        #expect(app.notes.posted.map(\.body) == [SetupNotices.passed(.powerMode)])
        #expect(stale.isEmpty, "the app showed the pass with Energy Mode still off at \(stale)")
        #expect(wordsWithTheNotice?.hasPrefix("On, checked") == true, "\(wordsWithTheNotice ?? "no notification")")
        #expect(model.canSwitchEnergyMode)
    }
}
