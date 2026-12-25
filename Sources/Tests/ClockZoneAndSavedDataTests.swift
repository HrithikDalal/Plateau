import Foundation
import Testing

private func calendar(_ zone: String) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: zone)!
    return c
}
private func at(_ c: Calendar, _ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
    c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
}

@MainActor private func storage() -> AppModel.Storage {
    AppModel.Storage(defaults: MemoryStateStore(), historyDirectory: FileManager.default.temporaryDirectory
        .appendingPathComponent("plateau-data-\(UUID().uuidString)", isDirectory: true))
}
@MainActor private func launch(_ mac: FakeMac, _ store: AppModel.Storage, prefs: FakeMacOSLimit? = nil,
                               change: (inout AppHooks) -> Void = { _ in }) -> AppModel {
    var hooks = mac.hooks
    if let prefs { hooks.readSystemLimit = { prefs.limitReading } }
    change(&hooks)
    let model = AppModel(launchMode: .normal, persist: true, hooks: hooks, storage: store)
    model.start()
    return model
}

/// The clock was wrong for a while (set ahead, then corrected).
@Suite("Clock set ahead and back")
@MainActor
struct ClockAheadAndBackTests {
    let year: TimeInterval = 365 * 86_400

    @Test func theScheduleRunsAgainAfterwards() {
        let mac = FakeMac(); let store = storage()
        let model = launch(mac, store)
        model.addTask(ScheduledTask(action: .lowPowerMode(true), start: mac.now + 3600, rule: .daily))
        mac.now += year; model.tick()               // the clock a year ahead
        mac.now -= year; model.tick()               // corrected
        model.taskLog = []
        mac.run(3700, every: 20, model: model)
        #expect(model.taskLog.count == 1, "due an hour after: \(model.taskLog.count) in the log")
    }

    @Test func aTaskThatRanDoesntRunAgainWhenTheClockStepsBackALittle() {
        let mac = FakeMac()
        let model = launch(mac, storage())
        model.addTask(ScheduledTask(action: .lowPowerMode(true), start: mac.now + 60, rule: .daily))
        mac.run(65, model: model)
        #expect(model.taskLog.count == 1)
        mac.now -= 30
        mac.run(120, model: model)
        #expect(model.taskLog.count == 1)
    }

    @Test func historyGoesOnBeingRecordedAndSaved() {
        let mac = FakeMac(); let store = storage()
        let model = launch(mac, store)
        mac.now += year; model.tick()
        mac.now -= year; model.tick()
        mac.level.percent = 55
        mac.run(1200, every: 20, model: model)
        #expect(model.history.window(1200, endingAt: mac.now).filter { $0.percent == 55 }.count >= 15)
        // A kill, not a quit.
        let again = launch(mac, store)
        #expect(again.realHistory.samples.contains { $0.percent == 55 }, "saved every 5 minutes")
    }

    @Test func keepAwakeIsntStretched() {
        let mac = FakeMac()
        let model = launch(mac, storage())
        model.sleepControl.start(.minutes30, now: mac.now)
        mac.now -= 86_400
        model.tick()
        #expect(model.sleepControl.remaining(now: mac.now) ?? 0 <= 1800, model.sleepControl.isOn ? "\(model.sleepControl.status(now: mac.now))" : "off")
    }
}

@Suite("Quitting or a dropped reply in the middle of a task")
@MainActor
struct TaskInterruptedTests {
    @Test func theLogDoesntWaitForeverForAnAnswer() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        mac.level.percent = 60; mac.charging = true
        let store = storage()
        let model = launch(mac, store, prefs: prefs)
        mac.run(30, model: model)
        model.addTask(ScheduledTask(action: .setChargeLimit(70), start: mac.now + 5, rule: .once))
        mac.replyDelay = 1
        mac.run(5, model: model)
        #expect(model.taskLog.first?.outcome == AppModel.sentToHelperOutcome)
        let again = launch(mac, store, prefs: prefs)          // killed, opened again
        #expect(again.taskLog.first?.outcome != AppModel.sentToHelperOutcome, "\(again.taskLog.map(\.outcome))")
    }

    /// One reply lost at the minute a task is due: the helper answers again 5 s later.
    @Test func oneLostReplyDoesntCostTheTask() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        mac.level.percent = 60
        let model = launch(mac, storage(), prefs: prefs)
        mac.run(30, model: model)
        model.addTask(ScheduledTask(action: .setChargeLimit(70), start: mac.now + 40, rule: .once))
        mac.run(35, model: model)
        mac.helperDown = true
        mac.run(5, model: model)          // whichever request goes out now fails
        model.refreshHelper(force: true)
        mac.run(5, model: model)
        mac.helperDown = false
        mac.run(60, model: model)
        #expect(prefs.values.limit == 70, "\(model.taskLog.map(\.outcome))")
    }

    /// The wait for the helper doesn't last until a clock that was set back catches up.
    @Test func aClockSetBackWithoutTheHelperDoesntStopTheSchedule() {
        let mac = FakeMac()
        let model = launch(mac, storage())
        mac.run(30, model: model)
        mac.helperDown = true
        model.refreshHelper(force: true)
        mac.run(10, model: model)
        mac.now -= 86_400
        model.addTask(ScheduledTask(action: .lowPowerMode(true), start: mac.now + 60, rule: .once))
        mac.run(180, model: model)
        #expect(model.taskLog.count == 1)
    }

    /// A reply lost just before the Mac slept isn't "over a minute without the helper" on waking.
    @Test func wakingDoesntSayTheHelperIsLost() {
        let mac = FakeMac(); let port = PostBox()
        let model = launch(mac, storage()) { $0.notifier = port }
        mac.run(30, model: model)
        mac.helperDown = true
        model.refreshHelper(force: true)
        mac.run(5, model: model)
        model.systemWillSleep()
        mac.now += 8 * 3600
        mac.helperDown = false; mac.replyDelay = 0.5
        model.systemDidWake()
        mac.run(30, model: model)
        #expect(model.helper == .connected)
        #expect(port.notes.isEmpty, "\(port.notes.map(\.body))")
    }
}

final class PostBox: NotificationPort {
    var notes: [PlateauNotification] = []
    func post(_ note: PlateauNotification) { notes.append(note) }
}

@Suite("Saved files that can't be read")
@MainActor
struct UnreadableFilesTests {
    @Test func aStateThatCantBeReadAtAllIsKept() {
        let mac = FakeMac(); let store = storage()
        let cut = Data(#"{"settings":{"chargeLimit":70},"tasks":[{"id"#.utf8)
        store.defaults.set(cut, forKey: "plateau.state")
        launch(mac, store).persist()
        withExtendedLifetime(mac) {}
        #expect(store.defaults.data(forKey: AppModel.unreadableStateKey) == cut)
    }

    @Test func aHistoryThatCantBeReadIsKept() throws {
        let mac = FakeMac(); let store = storage()
        let file = store.historyDirectory.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: store.historyDirectory, withIntermediateDirectories: true)
        let cut = Data(#"{"samples":[{"percent":60"#.utf8)
        try cut.write(to: file)
        launch(mac, store).persist()
        withExtendedLifetime(mac) {}
        #expect(try Data(contentsOf: store.historyDirectory.appendingPathComponent("history.unreadable.json")) == cut)
    }
}

@Suite("Links with a wrong or missing number")
@MainActor
struct LinkNumberTests {
    private func open(_ link: String) throws -> (asked: [String], said: String?) {
        let mac = FakeMac()
        let model = launch(mac, storage())
        mac.run(10, model: model)
        var asked: [String] = []
        model.confirmLink = { asked.append($0); return false }
        model.handle(url: try #require(URL(string: link)))
        return (asked, model.lastActionMessage)
    }

    @Test(arguments: ["plateau://limit", "plateau://limit/80%25", "plateau://limit/eighty", "plateau://discharge", "plateau://discharge/half"])
    func aMissingNumberIsSaid(link: String) throws {
        let r = try open(link)
        #expect(r.asked.isEmpty && r.said != nil, "\(r)")
    }

    /// "awake/on" is a link; "lowpower/on" asked to turn it off.
    @Test(arguments: ["plateau://lowpower/on", "plateau://lowpower", "plateau://lowpower/2"])
    func lowPowerTakesOnlyOneOrNought(link: String) throws {
        let r = try open(link)
        #expect(r.asked.isEmpty && r.said != nil, "\(r)")
    }
}

/// Any web page can open a link: no number in one may stop Plateau.
@Suite("A link with a huge number")
@MainActor
struct HugeNumberLinkTests {
    @Test(arguments: [("9223372036854775807", 100), ("-9223372036854775808", 50), ("9223372036854775807000", nil as Int?)])
    func isAskedAboutLikeAnyOther(number: String, set: Int?) throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let model = launch(mac, storage(), prefs: prefs)
        mac.run(10, model: model)
        var asked: [String] = []
        model.confirmLink = { asked.append($0); return true }
        model.handle(url: try #require(URL(string: "plateau://limit/" + number)))
        #expect(asked.count == (set == nil ? 0 : 1))
        #expect(prefs.values.limit == set ?? 80)
    }
}

/// A Mac that travels: repeating tasks keep their time of day, as they do when the clocks change.
@Suite("The schedule in another time zone")
@MainActor
struct TimeZoneTests {
    let delhi = calendar("Asia/Kolkata"), london = calendar("Europe/London"), newYork = calendar("America/New_York")

    /// Launched in Delhi on 1 December 2026 at noon.
    private func start(_ zone: Box<TimeZone>) -> (FakeMac, AppModel, AppModel.Storage) {
        let mac = FakeMac(); let store = storage()
        mac.now = at(delhi, 2026, 12, 1, 12)
        return (mac, launch(mac, store) { $0.timeZone = { zone.value } }, store)
    }

    @Test func aDailyTaskKeepsItsTimeOfDay() {
        let zone = Box(delhi.timeZone)
        let (mac, model, _) = start(zone)
        model.addTask(ScheduledTask(action: .lowPowerMode(true), start: at(delhi, 2026, 12, 1, 22, 30), rule: .daily))
        zone.value = london.timeZone
        mac.now = at(london, 2026, 12, 2, 20); model.tick()
        model.taskLog = []
        #expect(model.scheduler.next(model.tasks[0], now: mac.now) == at(london, 2026, 12, 2, 22, 30))
        mac.run(3 * 3600, every: 60, model: model)
        #expect(model.taskLog.map(\.occurrence) == [at(london, 2026, 12, 2, 22, 30)])
    }

    /// Run at 09:00 in Delhi, then a flight west: 09:00 comes round again the same day, and isn't due again.
    @Test func theSameDaysTimeDoesntRunTwice() {
        let zone = Box(delhi.timeZone)
        let (mac, model, _) = start(zone)
        // A start with fractions of a second, as the clock gives.
        model.addTask(ScheduledTask(action: .lowPowerMode(true), start: at(delhi, 2026, 12, 2, 9).addingTimeInterval(0.123456), rule: .daily))
        mac.now = at(delhi, 2026, 12, 2, 8, 59)
        mac.run(120, model: model)
        #expect(model.taskLog.count == 1)
        zone.value = newYork.timeZone               // 22:31 the evening before in New York
        model.tick()
        let next = model.scheduler.next(model.tasks[0], now: mac.now)
        #expect(next.map { abs($0.timeIntervalSince(at(newYork, 2026, 12, 3, 9))) < 1 } == true, "\(String(describing: next)): what Up next says")
        mac.run(20 * 3600, every: 60, model: model)
        #expect(model.taskLog.count == 1, "\(model.taskLog.map(\.occurrence))")
        mac.run(24 * 3600, every: 60, model: model)
        #expect(model.taskLog.count == 2)
    }

    @Test func aTaskThatRunsOnceKeepsItsMomentAndRunsOnce() {
        let zone = Box(delhi.timeZone)
        let (mac, model, _) = start(zone)
        let due = at(delhi, 2026, 12, 1, 14)
        model.addTask(ScheduledTask(action: .lowPowerMode(true), start: due, rule: .once))
        zone.value = newYork.timeZone
        mac.run(3 * 3600, every: 60, model: model)
        #expect(model.taskLog.map(\.occurrence) == [due])
        zone.value = delhi.timeZone
        mac.run(24 * 3600, every: 60, model: model)
        #expect(model.taskLog.count == 1)
    }

    /// Closed in Delhi, opened in London: the zone the times are in is saved with them. There and back changes nothing.
    @Test func itWorksAcrossARelaunchAndThereAndBack() {
        let zone = Box(delhi.timeZone)
        let (mac, model, store) = start(zone)
        let task = ScheduledTask(action: .topUp, start: at(delhi, 2026, 12, 5, 7), rule: .weekly([7]))
        model.addTask(task)
        model.persist()
        zone.value = london.timeZone
        let again = launch(mac, store) { $0.timeZone = { zone.value } }
        #expect(again.tasks[0].start == at(london, 2026, 12, 5, 7))
        zone.value = delhi.timeZone
        again.tick()
        #expect(again.tasks[0] == task)
    }

    /// Chosen in the new zone before the next reading: it's already right.
    @Test func aTaskAddedRightAfterTheChangeIsntMoved() {
        let zone = Box(delhi.timeZone)
        let (mac, model, _) = start(zone)
        defer { withExtendedLifetime(mac) {} }
        zone.value = london.timeZone
        let task = ScheduledTask(action: .topUp, start: at(london, 2026, 12, 5, 7), rule: .daily)
        model.addTask(task)
        model.tick()
        #expect(model.tasks[0].start == task.start)
    }
}
