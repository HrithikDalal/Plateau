import Foundation
import Testing

@Suite("First launch: offer to install the helper")
@MainActor
final class HelperPromptTests {
    /// The model's hooks hold each fake Mac unowned, so they must outlive the test.
    private var macs: [FakeMac] = []

    func launch(helper: Bool, runner given: FakeAdminRunner? = nil, store: MemoryStateStore? = nil,
                mode: LaunchMode = .normal) -> AppModel {
        let mac = FakeMac()
        mac.installed = helper
        macs.append(mac)
        var hooks = mac.hooks
        hooks.adminRunner = given ?? FakeAdminRunner()
        hooks.helperFilesInstalled = { helper }
        let storage = store.map {
            AppModel.Storage(defaults: $0, historyDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("plateau-prompt-\(UUID().uuidString)", isDirectory: true))
        }
        let model = AppModel(launchMode: mode, persist: storage != nil, hooks: hooks, storage: storage)
        model.start()
        return model
    }

    @Test func shownOnFirstLaunchWithoutAHelper() {
        #expect(launch(helper: false).helperPromptShowing)
    }

    @Test func notShownWhenAHelperIsAlreadyInstalled() {
        let model = launch(helper: true)
        #expect(!model.helperPromptShowing)
        #expect(model.helperPromptAnswered)
    }

    @Test func notShownInTheSimulator() {
        #expect(!launch(helper: false, mode: .simulationOnly).helperPromptShowing)
    }

    @Test func notNowClosesItAndAsksForNothing() {
        let runner = FakeAdminRunner()
        let model = launch(helper: false, runner: runner)
        model.answerHelperPrompt(install: false)
        #expect(!model.helperPromptShowing)
        #expect(model.helperPromptAnswered)
        #expect(runner.requests.isEmpty)
    }

    @Test func installStartsTheSameInstallAsTheHelperSection() {
        let runner = FakeAdminRunner()
        let model = launch(helper: false, runner: runner)
        model.answerHelperPrompt(install: true)
        #expect(!model.helperPromptShowing)
        #expect(runner.requests == [AppModel.adminRequest(for: .install)])
        #expect(model.helperActionRunning == .install)
    }

    /// A copy of Plateau that can't install (its helper files missing or changed): Install asks for no
    /// password, and the Helper section it lands on gives the reason.
    @Test func installThatCantRunLeavesTheReasonInTheHelperSection() {
        let runner = FakeAdminRunner()
        runner.unavailableReason = "This copy of Plateau doesn't carry its helper."
        let model = launch(helper: false, runner: runner)
        #expect(model.helperPromptShowing)
        model.answerHelperPrompt(install: true)
        #expect(runner.requests.isEmpty)
        #expect(model.helperActionRunning == nil)
        #expect(model.helperActionBlocker == "This copy of Plateau doesn't carry its helper.")
    }

    @Test func answeredOnceItNeverShowsAgain() {
        let store = MemoryStateStore()
        launch(helper: false, store: store).answerHelperPrompt(install: false)
        #expect(!launch(helper: false, store: store).helperPromptShowing)
    }

    @Test func unansweredItShowsAgainNextLaunch() {
        let store = MemoryStateStore()
        let first = launch(helper: false, store: store)
        #expect(first.helperPromptShowing)
        first.save()
        #expect(launch(helper: false, store: store).helperPromptShowing)
    }

    @Test func removingTheHelperLaterDoesntBringItBack() {
        let store = MemoryStateStore()
        _ = launch(helper: true, store: store)
        #expect(!launch(helper: false, store: store).helperPromptShowing)
    }

    @Test func wordingSaysWhatItDoesAndWhereToFindItLater() {
        #expect(HelperPrompt.title == "Set up the charge controller")
        #expect(HelperPrompt.what == "Plateau can watch your battery on its own. To control charging it installs a small helper that runs as administrator; macOS asks for your password once.")
        #expect(HelperPrompt.afterwards == "Afterwards Plateau tests each feature on this Mac when it can (for example, it switches the charger off for a minute and back on) and turns on the ones that pass. You'll see each test as it runs, and you can stop it.")
        #expect(HelperPrompt.later.contains("Hardware & Safety"))
        #expect(HelperPrompt.later.contains("Helper"))
        #expect(HelperPrompt.later.contains("\"No\u{00A0}helper\""))   // the footer's words, on one line
        #expect(HelperPrompt.install == "Install helper")
        #expect(HelperPrompt.skip == "Not now")
    }
}
