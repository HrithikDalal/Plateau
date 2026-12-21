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
            prompt: "Plateau wants to install its helper. It changes charging only for features you switch on."))
        #expect(AppModel.adminRequest(for: .update) == AdminRequest(arguments: ["install", sha],
            prompt: "Plateau wants to update its helper to the version this app carries."))
        #expect(AppModel.adminRequest(for: .start) == AdminRequest(arguments: ["start"],
            prompt: "Plateau wants to start its helper again."))
        #expect(AppModel.adminRequest(for: .remove(acceptLeftovers: false)) == AdminRequest(arguments: ["remove"],
            prompt: "Plateau wants to remove its helper. It undoes every hardware change first."))
        #expect(AppModel.adminRequest(for: .remove(acceptLeftovers: true)) == AdminRequest(arguments: ["remove", "--accept-leftovers"],
            prompt: "Plateau wants to remove its helper and leave macOS's Charge Limit or the MagSafe light as they are now."))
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
            text: "Helper installed and running. Charge control stays off until you switch features on.",
            isProblem: false, offers: [], offersIssueLink: false))
        #expect(mac.sent.count > sentBefore, "the helper's status was asked for again")
    }

    @Test func successTextsPerAction() {
        let cases: [(HelperAction, String)] = [
            (.update, "Helper updated and running."),
            (.start, "Helper running again."),
            (.remove(acceptLeftovers: false), "Helper removed. Every hardware change was undone first."),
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
                                                               isProblem: false, offers: [], offersIssueLink: false))
        #expect(mac.sent.count == sentBefore, "no refresh after a cancel")
        #expect(model.helperActionRunning == nil)
    }

    @Test func refusedRemovalOffersStartAndRemoveAnyway() {
        let runner = FakeAdminRunner()
        let (_, model) = start(runner)
        model.performHelperAction(.remove(acceptLeftovers: false))
        runner.answer(.finished(status: 3, output: "Rollback incomplete."))
        let result = model.helperActionResult
        #expect(result?.text == "The helper wasn't removed: macOS's Charge Limit or the MagSafe light couldn't be put back. Check System Settings → Battery → Charging.")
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
        #expect(result?.text == "The helper wasn't removed: the charger key reads \"off\" but Plateau recorded no change. Plateau won't override this.")
        #expect(result?.offers == [.start])
        #expect(result?.offersIssueLink == true)
    }

    @Test func otherFailureShowsTheLastLine() {
        let runner = FakeAdminRunner()
        let (mac, model) = start(runner)
        model.performHelperAction(.update)
        mac.installed = false   // the script stopped the service and couldn't start it again
        runner.answer(.finished(status: 1, output: "a\nThe running helper did not stop; nothing was changed.\n"))
        #expect(model.helperActionResult?.text == "The helper action didn't finish: The running helper did not stop; nothing was changed.")
        #expect(model.helperActionResult?.isProblem == true)
        #expect(model.helperActionResult?.offers == [.start], "stopped after the refresh, so Start is offered")
    }

    @Test func couldNotRunWhileRunningOffersNothing() {
        let runner = FakeAdminRunner()
        let (_, model) = start(runner)
        model.performHelperAction(.update)
        runner.answer(.couldNotRun("Plateau's admin script didn't finish."))
        #expect(model.helperActionResult?.text == "The helper action didn't finish: Plateau's admin script didn't finish.")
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
