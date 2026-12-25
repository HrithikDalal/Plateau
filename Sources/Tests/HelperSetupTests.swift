import Foundation
import Testing

/// Records each admin request and holds its callback until the test answers.
@MainActor
final class FakeAdminRunner: AdminRunner {
    var unavailableReason: String?
    private(set) var requests: [AdminRequest] = []
    private var pending: (@MainActor (AdminOutcome) -> Void)?
    var waiting: Bool { pending != nil }

    func run(_ request: AdminRequest, completion: @escaping @MainActor (AdminOutcome) -> Void) {
        requests.append(request)
        pending = completion
    }
    func answer(_ outcome: AdminOutcome) {
        let done = pending
        pending = nil
        done?(outcome)
    }
}

@Suite("Helper setup: install, update, start and remove from the app")
@MainActor
final class HelperSetupTests {
    let sha = BuildInfo.helperSHA256
    /// Every fake Mac a test made: the model's hooks hold them unowned, so they must outlive the test.
    private var macs: [FakeMac] = []

    func start(_ runner: FakeAdminRunner?, filesInstalled: Bool = true,
               mac given: FakeMac? = nil, mode: LaunchMode = .normal) -> (FakeMac, AppModel) {
        let mac = given ?? FakeMac()
        macs.append(mac)
        var hooks = mac.hooks
        hooks.adminRunner = runner
        hooks.helperFilesInstalled = { filesInstalled }
        let model = AppModel(launchMode: mode, persist: false, hooks: hooks)
        model.start()
        return (mac, model)
    }

    @Test func setupStatesFollowTheLink() {
        let ours = BuildInfo.helperSource
        func state(_ c: HelperConnection, build: String? = nil, files: Bool = true, unused: Bool = false) -> HelperSetupState {
            HelperSetupState.from(unused: unused, connection: c, helperBuild: build, ours: ours, filesInstalled: files)
        }
        #expect(state(.connected, unused: true) == .unused)
        #expect(state(.connected) == .running)
        #expect(state(.connected, build: ours) == .running)
        #expect(state(.connected, build: "different") == .differentCode)
        #expect(state(.incompatible(2)) == .differentCode)
        #expect(state(.notInstalled, files: true) == .stopped)
        #expect(state(.error("no answer"), files: true) == .stopped)
        #expect(state(.notInstalled, files: false) == .notInstalled)
        #expect(state(.error("no answer"), files: false) == .notInstalled)
    }

    @Test func modelStateFromTheFakeMac() {
        let (mac, model) = start(FakeAdminRunner())
        #expect(model.helperSetup == .running)
        mac.installed = false
        model.refreshHelper(force: true)
        #expect(model.helperSetup == .stopped)
        let (_, fresh) = start(FakeAdminRunner(), filesInstalled: false, mac: { let m = FakeMac(); m.installed = false; return m }())
        #expect(fresh.helperSetup == .notInstalled)
    }

    @Test func requestsAreFixed() {
        #expect(AppModel.adminRequest(for: .install) == AdminRequest(arguments: ["install", sha],
            prompt: "Plateau wants to install its helper. It will check each feature on this Mac and switch on the ones that pass."))
        #expect(AppModel.adminRequest(for: .update) == AdminRequest(arguments: ["install", sha],
            prompt: "Plateau wants to update its helper to the version this app carries. It will check each feature on this Mac and switch on the ones that pass."))
        #expect(AppModel.adminRequest(for: .start) == AdminRequest(arguments: ["start"],
            prompt: "Plateau wants to start its helper again."))
        #expect(AppModel.adminRequest(for: .remove(acceptLeftovers: false)) == AdminRequest(arguments: ["remove"],
            prompt: "Plateau wants to remove its helper. It first undoes its changes to the charger and macOS's Charge Limit."))
        #expect(AppModel.adminRequest(for: .remove(acceptLeftovers: true)) == AdminRequest(arguments: ["remove", "--accept-leftovers"],
            prompt: "Plateau wants to remove its helper and leave macOS's Charge Limit as it is now."))
    }

    @Test func installSuccessRefreshesTheHelper() {
        let runner = FakeAdminRunner()
        let (mac, model) = start(runner)
        model.performHelperAction(.install)
        #expect(runner.requests == [AppModel.adminRequest(for: .install)])
        #expect(model.helperActionRunning == .install)
        let sentBefore = mac.sent.count
        runner.answer(.finished(status: 0, output: "Installed and running."))
        #expect(model.helperActionRunning == nil)
        #expect(model.helperActionResult == HelperActionResult(
            text: "Helper installed and running. Plateau now checks each feature on this Mac and switches on the ones that pass.",
            isProblem: false, offers: [], offersIssueLink: false, details: nil))
        #expect(mac.sent.count > sentBefore, "the helper's status was asked for again")
    }

    @Test func successTextsPerAction() {
        let cases: [(HelperAction, String)] = [
            (.update, "Helper updated and running."),
            (.start, "Helper running again."),
            (.remove(acceptLeftovers: false), "Helper removed. Plateau's changes to the charger and macOS's Charge Limit were undone first."),
        ]
        for (action, text) in cases {
            let runner = FakeAdminRunner()
            let (_, model) = start(runner)
            model.performHelperAction(action)
            runner.answer(.finished(status: 0, output: ""))
            #expect(model.helperActionResult?.text == text)
            #expect(model.helperActionResult?.isProblem == false)
        }
    }

    @Test func cancelledInstallChangesNothing() {
        let runner = FakeAdminRunner()
        let (mac, model) = start(runner)
        model.performHelperAction(.install)
        let sentBefore = mac.sent.count
        runner.answer(.cancelled)
        #expect(model.helperActionResult == HelperActionResult(text: "Cancelled: nothing was changed.",
                                                               isProblem: false, offers: [], offersIssueLink: false, details: nil))
        #expect(mac.sent.count == sentBefore, "no refresh after a cancel")
        #expect(model.helperActionRunning == nil)
    }

    @Test func installPromptSaysItChecks() {
        #expect(AppModel.adminRequest(for: .install).prompt == "Plateau wants to install its helper. It will check each feature on this Mac and switch on the ones that pass.")
    }

    @Test func removeAndForgetPassesTheFlag() {
        #expect(AppModel.adminRequest(for: .remove(acceptLeftovers: false, forget: true)).arguments == ["remove", "--forget"])
        #expect(AppModel.adminRequest(for: .remove(acceptLeftovers: true, forget: true)).arguments == ["remove", "--accept-leftovers", "--forget"])
        #expect(AppModel.adminRequest(for: .remove(acceptLeftovers: false, forget: true)).prompt.contains("forget"))
    }

    @Test func aRefusedRemoveAndForgetKeepsForgetting() {
        let runner = FakeAdminRunner()
        let (_, model) = start(runner)
        model.performHelperAction(.remove(acceptLeftovers: false, forget: true))
        runner.answer(.finished(status: 3, output: "Rollback incomplete."))
        #expect(model.helperActionResult?.offers == [.remove(acceptLeftovers: true, forget: true), .start])
    }

    @Test func refusedRemovalOffersStartAndRemoveAnyway() {
        let runner = FakeAdminRunner()
        let (_, model) = start(runner)
        model.performHelperAction(.remove(acceptLeftovers: false))
        runner.answer(.finished(status: 3, output: "Rollback incomplete."))
        let result = model.helperActionResult
        #expect(result?.text == "The helper wasn't removed: macOS's Charge Limit couldn't be put back. Check System Settings → Battery → Charging.")
        #expect(result?.isProblem == true)
        #expect(result?.offers == [.remove(acceptLeftovers: true), .start])
        #expect(result?.offersIssueLink == false)
    }

    @Test func chargerWarningOffersOnlyStartAndAnIssue() {
        let runner = FakeAdminRunner()
        let (_, model) = start(runner)
        model.performHelperAction(.remove(acceptLeftovers: false))
        runner.answer(.finished(status: 4, output: ""))
        let result = model.helperActionResult
        #expect(result?.text == "The helper wasn't removed: the charger reads as switched off, and Plateau has no record of doing that. Your Mac may not be charging. Quit any other battery app, restart the Mac, then try again.")
        #expect(result?.offers == [.start])
        #expect(result?.offersIssueLink == true)
    }

    @Test func failedUpdateKeepsTheWholeOutput() {
        let runner = FakeAdminRunner()
        let (mac, model) = start(runner)
        model.performHelperAction(.update)
        mac.installed = false   // the script stopped the service and couldn't start it again
        let output = "Helper: Plateau helper\nlaunchd didn't start the helper.\nLook at: the log"
        runner.answer(.finished(status: 1, output: output))
        #expect(model.helperActionResult?.text == "The helper wasn't updated. The details below say why.")
        #expect(model.helperActionResult?.details == output)
        #expect(model.helperActionResult?.isProblem == true)
        #expect(model.helperActionResult?.offers == [.start], "stopped after the refresh, so Start is offered")
    }

    @Test func failureTextsPerAction() {
        for (action, text) in [(HelperAction.install, "The helper wasn't installed. The details below say why."),
                               (.start, "The helper didn't start. The details below say why.")] {
            let runner = FakeAdminRunner()
            let (_, model) = start(runner)
            model.performHelperAction(action)
            runner.answer(.finished(status: 1, output: "x"))
            #expect(model.helperActionResult?.text == text)
        }
    }

    /// uninstall-helper.sh exit 1 after --reset: the charger wasn't confirmed back. Its last
    /// line is only "how to start the service again", so the cause gets its own words.
    @Test func refusedRemovalForTheChargerSaysSo() {
        let runner = FakeAdminRunner()
        let (mac, model) = start(runner)
        model.performHelperAction(.remove(acceptLeftovers: false))
        mac.installed = false
        let output = "Rollback incomplete. Nothing was removed.\nThe helper service is stopped. To start it again: sudo launchctl bootstrap …"
        runner.answer(.finished(status: 1, output: output))
        let result = model.helperActionResult
        #expect(result?.text == "The helper wasn't removed: Plateau couldn't confirm the charger is back to normal, so it kept the helper, which can still put it back. Start the helper again, then try once more.")
        #expect(result?.details == output)
        #expect(result?.offers == [.start])
    }

    /// A Remove that worked isn't "lost contact" a minute later.
    @Test func removedHelperIsNotLostContact() {
        let runner = FakeAdminRunner()
        let (mac, model) = start(runner)
        model.performHelperAction(.remove(acceptLeftovers: false))
        mac.installed = false
        runner.answer(.finished(status: 0, output: ""))
        let now = mac.now
        #expect(model.helperProblem(now: now) == nil)
        #expect(model.helperProblem(now: now.addingTimeInterval(AppModel.helperLostAfter + 5)) == nil)
    }

    /// While the password dialog is open or the script runs, nothing new may start that the helper's
    /// restart would end halfway.
    @Test func noTaskStartsWhileAHelperActionRuns() {
        let runner = FakeAdminRunner()
        let (_, model) = start(runner)
        model.performHelperAction(.update)
        let why = model.startDischarge(to: 50)
        #expect(why == "Plateau's helper is being changed; wait for that to finish")
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(model.dischargeBlocker?.short == "Helper busy")
        #expect(model.calibrationBlocker?.full == "Plateau's helper is being changed; wait for that to finish")
        #expect(model.calibrationBlocker?.short == "Helper busy", "the tile's caption: not \"macOS's limit is on\"")
        runner.answer(.cancelled)
        #expect(model.dischargeBlocker?.short != "Helper busy")
    }

    /// Starting the helper only gives control back, so a running task doesn't block it.
    @Test func startIsNotBlockedByATask() {
        let runner = FakeAdminRunner()
        let (mac, model) = start(runner)
        #expect(model.startDischarge(to: 50) == nil)
        mac.run(10, model: model)
        #expect(model.helperActionBlocker(for: .start) == nil)
        #expect(model.helperActionBlocker(for: .update) == "Stop the discharge first: changing the helper stops it.")
        mac.installed = false
        model.refreshHelper(force: true)
        model.performHelperAction(.start)
        #expect(runner.requests == [AppModel.adminRequest(for: .start)])
    }

    /// A fake Mac where Top up and calibration can run (macOS's limit settable through the helper).
    func startWithLimit() -> (FakeAdminRunner, AppModel) {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        macs.append(mac)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let runner = FakeAdminRunner()
        hooks.adminRunner = runner
        hooks.helperFilesInstalled = { true }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return (runner, model)
    }

    @Test func noTopUpWhileAHelperActionRuns() {
        let (_, model) = startWithLimit()
        #expect(model.topUpBlocker == nil)
        model.performHelperAction(.update)
        #expect(model.topUpBlocker?.short == "Helper busy")
        model.toggleTopUp()
        #expect(!model.controller.topUpActive)
    }

    /// A scheduled Top up that comes due while the helper is being changed is refused and logged.
    @Test func noScheduledTaskStartsWhileAHelperActionRuns() {
        let (_, model) = startWithLimit()
        let now = macs[0].now
        model.addTask(ScheduledTask(action: .topUp, start: now.addingTimeInterval(-1), rule: .once))
        model.performHelperAction(.update)
        model.runSchedule(now: now)
        #expect(!model.controller.topUpActive)
        #expect(model.taskLog.first?.outcome.contains("helper is being changed") == true, "\(model.taskLog.first?.outcome ?? "no log")")
    }

    @Test func blockedWhileCalibrating() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        macs.append(mac)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let runner = FakeAdminRunner()
        hooks.adminRunner = runner
        hooks.helperFilesInstalled = { true }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.startCalibration()
        #expect(model.controller.calibration != nil)
        #expect(model.helperActionBlocker == "Stop the calibration first: changing the helper stops it.")
    }

    @Test func couldNotRunWhileRunningOffersNothing() {
        let runner = FakeAdminRunner()
        let (_, model) = start(runner)
        model.performHelperAction(.update)
        runner.answer(.couldNotRun("Plateau's admin script didn't finish."))
        #expect(model.helperActionResult?.text == "The helper action didn't finish: Plateau's admin script didn't finish.")
        #expect(model.helperActionResult?.details == nil)
        #expect(model.helperActionResult?.offers == [], "the helper still answers")
    }

    @Test func blockedWhileDischargingOrTopUp() {
        let runner = FakeAdminRunner()
        let (mac, model) = start(runner)
        #expect(model.startDischarge(to: 50) == nil)
        mac.run(10, model: model)
        #expect(model.helperActionBlocker == "Stop the discharge first: changing the helper stops it.")
        model.performHelperAction(.update)
        #expect(runner.requests.isEmpty)

        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac2 = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        macs.append(mac2)
        var hooks = mac2.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let runner2 = FakeAdminRunner()
        hooks.adminRunner = runner2
        hooks.helperFilesInstalled = { true }
        let model2 = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model2.start()
        model2.toggleTopUp()
        #expect(model2.controller.topUpActive)
        #expect(model2.helperActionBlocker == "Stop the Top up first: changing the helper stops it.")
        model2.performHelperAction(.remove(acceptLeftovers: false))
        #expect(runner2.requests.isEmpty)
    }

    @Test func blockedWhenThisCopyCarriesNoHelper() {
        let runner = FakeAdminRunner()
        runner.unavailableReason = "This copy of Plateau doesn't carry its helper. Use the app from the release zip or from make app."
        let (_, model) = start(runner)
        #expect(model.helperActionBlocker == runner.unavailableReason)
        model.performHelperAction(.install)
        #expect(runner.requests.isEmpty)
    }

    @Test func oneActionAtATime() {
        let runner = FakeAdminRunner()
        let (_, model) = start(runner)
        model.performHelperAction(.update)
        #expect(model.helperActionBlocker == "Wait for the helper action that's running to finish.")
        model.performHelperAction(.remove(acceptLeftovers: false))
        #expect(runner.requests.count == 1)
    }

    @Test func noLostHelperWarningDuringAnAction() {
        let runner = FakeAdminRunner()
        let (mac, model) = start(runner)
        model.performHelperAction(.update)
        mac.helperDown = true
        model.refreshHelper(force: true)
        let now = mac.now
        #expect(model.helperProblem(now: now) == nil)
        #expect(model.helperProblem(now: now.addingTimeInterval(AppModel.helperLostAfter + 5)) == nil)
        runner.answer(.finished(status: 0, output: ""))
        // Afterwards the usual rule applies again, timed from the end of the action.
        model.refreshHelper(force: true)
        let after = now.addingTimeInterval(AppModel.helperLostAfter + 10)
        #expect(model.helperProblem(now: after) == nil)
        #expect(model.helperProblem(now: after.addingTimeInterval(AppModel.helperLostAfter + 1)) == .lostContact)
    }

    @Test func simulationHasNoHelperSetup() {
        let runner = FakeAdminRunner()
        let (_, model) = start(runner, mode: .simulationOnly)
        #expect(model.helperSetup == .unused)
        model.performHelperAction(.install)
        #expect(runner.requests.isEmpty)
    }

    @Test func noRunnerMeansUnused() {
        let (_, model) = start(nil)
        #expect(model.helperSetup == .unused)
    }
}
