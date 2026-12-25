import Foundation
import Testing

/// A task counts from when it's added or switched on, not from times already gone by.
@Suite("Schedule: times before a task was added or switched on")
@MainActor
struct ScheduleFormTests {
    private func start() -> (FakeMac, AppModel) {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        mac.level.percent = 70
        let model = mac.launch(limit: prefs)
        mac.run(30, model: model)
        return (mac, model)
    }

    @Test func aDailyTaskAddedAfterItsTimeTodayIsntLoggedAsMissed() {
        let (mac, model) = start()
        model.addTask(ScheduledTask(action: .topUp, start: mac.now.addingTimeInterval(-3 * 3600), rule: .daily))
        model.runSchedule(now: mac.now)
        #expect(model.taskLog.isEmpty, "\(model.taskLog.map(\.outcome))")
    }

    @Test func withCatchUpOnItDoesntRunAsSoonAsItsAdded() {
        let (mac, model) = start()
        model.catchUpMissed = true
        model.addTask(ScheduledTask(action: .topUp, start: mac.now.addingTimeInterval(-3 * 3600), rule: .daily))
        model.runSchedule(now: mac.now)
        #expect(!model.controller.topUpActive, "\(model.taskLog.map(\.outcome))")
    }

    @Test func switchedOnAgainItWaitsForItsNextTime() {
        let (mac, model) = start()
        model.catchUpMissed = true
        let t = ScheduledTask(action: .topUp, start: mac.now.addingTimeInterval(3600), rule: .daily, enabled: false)
        model.addTask(t)
        mac.now += 75 * 3600        // its times go by while it's off
        model.setTask(t.id, enabled: true)
        model.runSchedule(now: mac.now)
        #expect(!model.controller.topUpActive && model.taskLog.isEmpty, "\(model.taskLog.map(\.outcome))")
    }

    @Test func aTaskForAMinuteAgoStillRuns() {
        let (mac, model) = start()
        model.addTask(ScheduledTask(action: .topUp, start: mac.now.addingTimeInterval(-60), rule: .once))
        model.runSchedule(now: mac.now)
        #expect(model.controller.topUpActive, "\(model.taskLog.map(\.outcome))")
    }

    /// The form's menu and the line under it name the same thing to do.
    @Test func theFormGivesOneReasonNotTwo() {
        let prefs = FakeMacOSLimit(state: 0, limit: 80)
        let mac = FakeMac(macOSLimit: prefs)
        mac.installed = false; mac.helperDown = true
        let model = mac.launch(limit: prefs)
        let action = ScheduleAction.setChargeLimit(80)
        let note = model.scheduleNote(for: action) ?? "none", hint = model.scheduleHint(for: action) ?? "none"
        #expect(hint.contains("(\(note))"), "menu: \(note); line: \(hint)")
    }
}
