import Foundation
import Testing

extension FakeMac {
    /// The last setup request other than a status poll (a command is followed by a refresh).
    var lastSetupCommand: HelperRequest? { setupRequests.last { $0.command != .checkStatus } }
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
        #expect(mac.setupRequests.contains { $0.command == .stopCheck })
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
}
