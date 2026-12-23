import Foundation
import Testing
import UserNotifications

private let n0 = Date(timeIntervalSince1970: 1_800_000_000)

final class FakeNotificationPort: NotificationPort {
    var posted: [PlateauNotification] = []
    func post(_ note: PlateauNotification) { posted.append(note) }
}

private func st(_ mode: ControlMode, _ percent: Int, limit: Int = 80, discharge: Int? = nil, calibrated: Date? = nil,
                helper: HelperProblem? = nil, enforced: Bool = true) -> NotificationState {
    NotificationState(mode: mode, percent: percent, chargeLimit: limit, dischargeTarget: discharge,
                      lastCalibrationCompleted: calibrated, helperProblem: helper, limitEnforced: enforced)
}

private func allOn() -> NotificationSettings {
    var s = NotificationSettings()
    for k in NotificationKind.allCases { s.set(k, on: true) }
    return s
}

@Suite("Notifications: what is posted on each change")
struct NotificationPlannerTests {
    func kinds(_ old: NotificationState?, _ new: NotificationState, settings: NotificationSettings = allOn(),
               sim: Bool = false) -> [NotificationKind] {
        var p = NotificationPlanner()
        return p.plan(previous: old, current: new, settings: settings, isSimulation: sim, now: n0).map(\.kind)
    }

    @Test func theFirstReadingIsOnlyABaseline() {
        #expect(kinds(nil, st(.heatPaused, 80)).isEmpty, "already too warm at launch is on screen, not news")
    }

    @Test func limitReachedOnlyWhenSomethingReallyPausesCharging() {
        #expect(kinds(st(.charging, 79), st(.holding, 80)) == [.limitReached])
        #expect(kinds(st(.charging, 79), st(.holding, 80, enforced: false)).isEmpty, "the charger keeps going: no claim it stopped")
        #expect(kinds(st(.charging, 79, limit: 90), st(.holding, 80, limit: 80)).isEmpty, "a limit moved down isn't the battery arriving")
        #expect(kinds(st(.charging, 79), st(.holding, 80), settings: NotificationSettings()).isEmpty, "off by default")
    }

    @Test func endsOfThingsTheUserStarted() {
        #expect(kinds(st(.topUp, 99), st(.full, 100)) == [.topUpDone])
        #expect(kinds(st(.discharging, 78, discharge: 77), st(.holding, 77)) == [.dischargeDone])
        #expect(kinds(st(.discharging, 78, discharge: 77), st(.onBattery, 78)).isEmpty, "unplugged before the target: not done")
        #expect(kinds(st(.discharging, 78, discharge: 77), st(.charging, 78)).isEmpty, "stopped by hand above the target")
        #expect(kinds(st(.calibrating, 100), st(.holding, 80, calibrated: n0)) == [.calibrationDone])
        #expect(kinds(st(.holding, 80, calibrated: n0), st(.holding, 80, calibrated: n0)).isEmpty)
    }

    @Test func problemsPostAndAreOnByDefault() {
        let d = NotificationSettings()
        #expect(kinds(st(.charging, 50), st(.heatPaused, 50), settings: d) == [.tooWarm])
        #expect(kinds(st(.holding, 80), st(.holding, 80, helper: .lostContact), settings: d) == [.helperProblem])
        #expect(kinds(st(.holding, 80, helper: .lostContact), st(.holding, 80, helper: .lostContact), settings: d).isEmpty)
        #expect(kinds(st(.holding, 80, helper: .lostContact), st(.holding, 80, helper: .protocolMismatch), settings: d) == [.helperProblem])
    }

    /// Everywhere the same instruction, naming the button that does it.
    @Test func aHelperFromAnotherVersionSaysWhatToClick() {
        var p = NotificationPlanner()
        let what = "The helper is from another version of Plateau. Click Update helper… in Hardware & Safety."
        let posted = p.plan(previous: st(.holding, 80), current: st(.holding, 80, helper: .protocolMismatch), settings: NotificationSettings(), isSimulation: false, now: n0)
        #expect(posted.first?.body == what && HelperConnection.incompatible(6).label == what)
    }

    @Test func eachKindIsRateLimitedOnItsOwn() {
        var p = NotificationPlanner()
        let s = NotificationSettings()
        func warm(at t: Date) -> Int { p.plan(previous: st(.charging, 50), current: st(.heatPaused, 50), settings: s, isSimulation: false, now: t).count }
        #expect(warm(at: n0) == 1)
        #expect(warm(at: n0 + 1799) == 0, "within 30 minutes")
        #expect(warm(at: n0 - 60) == 1, "a clock that stepped back doesn't hold it back")
        #expect(warm(at: n0 + 1800 - 60) == 1)
        // A different helper problem isn't held back by the first.
        #expect(p.plan(previous: st(.holding, 80), current: st(.holding, 80, helper: .lostContact), settings: s, isSimulation: false, now: n0).count == 1)
        #expect(p.plan(previous: st(.holding, 80), current: st(.holding, 80, helper: .protocolMismatch), settings: s, isSimulation: false, now: n0 + 1).count == 1)
    }

    @Test func theSimulatorPostsOnlyWhenAskedAndKeepsItsOwnLimit() throws {
        var p = NotificationPlanner()
        var s = NotificationSettings()
        #expect(p.plan(previous: st(.charging, 50), current: st(.heatPaused, 50), settings: s, isSimulation: true, now: n0).isEmpty)
        s.notifyInSimulation = true
        #expect(p.plan(previous: st(.charging, 50), current: st(.heatPaused, 50), settings: s, isSimulation: true, now: n0).count == 1)
        #expect(p == NotificationPlanner(), "a simulated post changes nothing that's saved")
        #expect(p.plan(previous: st(.charging, 50), current: st(.heatPaused, 50), settings: s, isSimulation: false, now: n0).count == 1,
                "a pretend event doesn't hold back a real one")
        var back = try JSONDecoder().decode(NotificationPlanner.self, from: JSONEncoder().encode(p))
        #expect(back == p)
        #expect(back.plan(previous: st(.charging, 50), current: st(.heatPaused, 50), settings: s, isSimulation: false, now: n0 + 60).isEmpty, "the rate limit is saved")
    }

    @Test func settingsKeepOnlyChangesAndKnownKinds() throws {
        var s = NotificationSettings()
        s.set(.limitReached, on: true)
        s.set(.tooWarm, on: true)              // its default: not stored
        let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        #expect(json.contains("limitReached") && !json.contains("tooWarm"))
        let saved = #"{"overrides":{"limitReached":true,"aKindFromANewerVersion":true,"helperProblem":false},"notifyInSimulation":true}"#
        let d = try JSONDecoder().decode(NotificationSettings.self, from: Data(saved.utf8))
        #expect(d.isOn(.limitReached) && !d.isOn(.helperProblem) && d.isOn(.tooWarm) && d.notifyInSimulation)
    }
}

@Suite("Notifications: the app model")
@MainActor
struct AppNotificationTests {
    func launch(_ mac: FakeMac, port: FakeNotificationPort, storage: AppModel.Storage? = nil) -> AppModel {
        var hooks = mac.hooks
        hooks.notifier = port
        let model = AppModel(launchMode: .normal, persist: storage != nil, hooks: hooks, storage: storage)
        model.start()
        return model
    }

    @Test func lostContactOnlyAfterAMinuteAndOnlyIfTheHelperWasThere() {
        let mac = FakeMac(); let port = FakeNotificationPort()
        let model = launch(mac, port: port)
        mac.run(20, model: model)
        mac.helperDown = true
        mac.run(50, model: model)
        #expect(port.posted.isEmpty, "a short outage isn't news")
        mac.run(30, model: model)
        #expect(port.posted.map(\.kind) == [.helperProblem])
        mac.run(600, model: model)
        #expect(port.posted.count == 1, "said once, not every tick")
    }

    @Test func aHelperThatWasNeverInstalledIsNotLost() {
        let mac = FakeMac(); mac.installed = false; mac.helperDown = true
        let port = FakeNotificationPort()
        let model = launch(mac, port: port)
        mac.run(300, model: model)
        #expect(port.posted.isEmpty)
    }

    @Test func aDischargeReachingItsTargetIsPosted() {
        let mac = FakeMac(); let port = FakeNotificationPort()
        let model = launch(mac, port: port)
        mac.run(10, model: model)
        model.startDischarge(to: 77)
        mac.run(20, model: model)
        mac.level.percent = 77
        mac.run(20, model: model)
        #expect(port.posted.map(\.kind) == [.dischargeDone])
        #expect(port.posted.first?.body == "The battery is down to 77%.")
    }

    @Test func switchingToTheSimulatorIsNotATransition() {
        let mac = FakeMac(); let port = FakeNotificationPort()
        let model = launch(mac, port: port)
        model.notificationSettings.notifyInSimulation = true
        model.settings.heatProtectionEnabled = true
        mac.run(10, model: model)
        model.sim.temperatureC = 45      // the pretend battery is already too warm when the simulator starts
        model.sim.ambientC = 45
        model.simulation = true
        mac.run(10, model: model)
        #expect(model.requested.mode == .heatPaused)
        model.simulation = false
        mac.run(10, model: model)
        #expect(port.posted.isEmpty, "the simulator's first reading is a baseline, not news")
    }

    @Test func settingsAndTheRateLimitSurviveARelaunch() {
        let store = MemoryStateStore()
        let storage = AppModel.Storage(defaults: store, historyDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("plateau-notify-\(UUID().uuidString)", isDirectory: true))
        let mac = FakeMac(); let port = FakeNotificationPort()
        let first = launch(mac, port: port, storage: storage)
        first.notificationSettings.set(.limitReached, on: true)
        first.notificationSettings.set(.helperProblem, on: false)
        mac.run(10, model: first)
        first.startDischarge(to: 77)
        mac.run(10, model: first)
        mac.level.percent = 77
        mac.run(10, model: first)
        #expect(port.posted.map(\.kind) == [.dischargeDone])
        let again = launch(mac, port: port, storage: storage)
        #expect(again.notificationSettings.isOn(.limitReached) && !again.notificationSettings.isOn(.helperProblem))
        mac.level.percent = 80
        mac.run(10, model: again)
        again.startDischarge(to: 77)
        mac.run(10, model: again)
        mac.level.percent = 77
        mac.run(10, model: again)
        #expect(port.posted.count == 1, "the second discharge within 10 minutes is held back across the relaunch")
    }
}

@Suite("Notifications while Plateau is active")
struct ForegroundNotificationTests {
    /// Without a presenter macOS drops them while Plateau is frontmost, e.g. "Send a test" in Settings.
    @Test func bannersShowWhilePlateauIsActive() {
        #expect(ForegroundNotificationPresenter.options.contains(.banner))
        #expect(ForegroundNotificationPresenter.options.contains(.list))
        #expect(!ForegroundNotificationPresenter.options.contains(.sound))
    }
}

@Suite("Notifications: the helper's first answer")
@MainActor
struct HelperBaselineNotificationTests {
    /// The first status reply arrives after the first reading. A helper of another version isn't "news"
    /// against the starting "not installed", or it would be posted at every launch.
    @Test func aMismatchedHelperIsNotNewsAtLaunch() {
        let mac = FakeMac()
        let port = FakeNotificationPort()
        var hooks = mac.hooks
        hooks.notifier = port
        var held: [@MainActor (Result<HelperResponse, Error>) -> Void] = []
        hooks.sendToHelper = { _, done in held.append(done) }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.notificationSettings.set(.helperProblem, on: true)
        model.start()
        mac.run(10, model: model)
        #expect(!held.isEmpty)
        var old = HelperResponse(ok: true)
        old.protocolVersion = HelperIPC.protocolVersion + 1
        for done in held { done(.success(old)) }
        held.removeAll()
        mac.run(30, model: model)
        #expect(model.helper == .incompatible(HelperIPC.protocolVersion + 1))
        #expect(port.posted.isEmpty, "\(port.posted.map(\.title))")
    }
}

@Suite("Notification switches for events that can't happen")
@MainActor
struct NotificationAvailabilityTests {
    /// A switch for an event that can't happen here says so (its setting is kept).
    @Test func eventsThatCantHappenHereSaySo() {
        let mac = FakeMac(policy: WritePolicy())
        let model = mac.launch()
        #expect(model.notificationUnavailable(.dischargeDone)?.hasPrefix("Can't happen on this Mac") == true)
        #expect(model.notificationUnavailable(.calibrationDone) != nil)
        #expect(model.notificationUnavailable(.limitReached) == nil)
        #expect(model.notificationUnavailable(.weakCharger) == nil)
        model.simulation = true
        #expect(model.notificationUnavailable(.dischargeDone) == nil, "the simulator can do everything")
    }

    @Test func whereDischargeWorksItsNotificationCanHappen() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        let model = mac.launch()
        #expect(model.notificationUnavailable(.dischargeDone) == nil)
    }
}
