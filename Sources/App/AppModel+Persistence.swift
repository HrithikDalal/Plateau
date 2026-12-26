import Foundation

/// What Plateau saves between launches: settings and state in its defaults, the history in a file.
extension AppModel {
    fileprivate struct Stored: Codable {
        var settings: ChargeSettings
        var controller: ChargeController
        var tasks: [ScheduledTask]
        var taskLog: [ScheduleLogEntry]
        var catchUpMissed: Bool
        var updateInterval: Double
        /// Kept so an older Plateau can still read the file; `menuBarStyle` supersedes it.
        var showPercentInMenuBar: Bool
        var menuBarStyle: MenuBarStyle
        var popoverLayout: PopoverLayout
        var simulation: Bool
        var simSpeed: Double
        var lowPowerRules: LowPowerRules
        /// Optional so state saved by an older Plateau still loads.
        var lastReportedLimit: ReportedLimit?
        var notificationSettings: NotificationSettings?
        var notificationPlanner: NotificationPlanner?
        /// Nil while at the defaults (so state saved before the rules existed, and state that never
        /// changed them, encode as before).
        var energyModeRules: EnergyModeRules?
        /// True while Plateau has set the charger's Energy Mode to High; nil otherwise (so older state
        /// and state that never used it encode as before).
        var energyModeSetHigh: Bool?
        /// What the battery had before the low-battery rule's Low Power, while that's still to put back;
        /// nil otherwise (so older state and state that never used it encode as before).
        var lowRuleBatteryBefore: EnergyMode?
        /// True once the first-launch helper offer was answered (or a helper was found); nil before.
        var helperPromptAnswered: Bool?
        /// The time zone the tasks' times are in; absent in older state.
        var scheduleZone: String?
        /// 1 from 2026-12-20. Absent in state saved before then.
        var schema: Int?
        static let currentSchema = 1
    }

    /// Where the saved state is copied when some of it couldn't be read (a task or log entry from
    /// another version), before the next save replaces it.
    static let unreadableStateKey = "plateau.state.unreadable"

    private var historyURL: URL? {
        if let dir = storageOverride?.historyDirectory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("history.json")
        }
        guard defaults != nil, let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent(launchMode == .simulationOnly ? "Plateau/Simulation" : "Plateau", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    /// Samples `history.json` doesn't have yet: a week of history is 2 MB, too much to write every five minutes.
    private var recentHistoryURL: URL? { historyURL?.deletingLastPathComponent().appendingPathComponent("history-recent.json") }
    /// Past this many samples (six hours) the whole history is written again.
    static let recentHistoryLimit = 360

    /// Reads the saved history. A file that can't be read is kept beside it, before the next save replaces it.
    private func loadHistory() {
        unsavedHistory = []
        if let url = historyURL, let d = try? Data(contentsOf: url) {
            if let h = try? JSONDecoder().decode(BatteryHistory.self, from: d) {
                realHistory = h
                historyFileIsSound = true
            } else {
                try? d.write(to: url.deletingLastPathComponent().appendingPathComponent("history.unreadable.json"), options: .atomic)
            }
        }
        if let url = recentHistoryURL, let d = try? Data(contentsOf: url), let recent = try? JSONDecoder().decode([HistorySample].self, from: d) {
            realHistory.merge(recent)
            unsavedHistory = recent
        }
    }

    func load() {
        isLoading = true
        defer { isLoading = false }
        loadHistory()
        guard let d = defaults?.data(forKey: "plateau.state") else { return }
        if let s = try? JSONDecoder().decode(Stored.self, from: d) {
            // Entries that didn't decode were dropped one by one; keep the original for inspection.
            if Self.droppedEntries(in: d, tasks: s.tasks.count, log: s.taskLog.count) { defaults?.set(d, forKey: Self.unreadableStateKey) }
            settings = s.settings
            controller = s.controller
            controller.sleepPending = false
            controller.calibration?.resume()
            controller.endHolds(now: currentDate())   // a pause ends with Plateau, also with a crash; its limit goes back
            tasks = s.tasks
            taskLog = s.taskLog
            for i in taskLog.indices where taskLog[i].outcome == Self.sentToHelperOutcome { taskLog[i].outcome = Self.quitBeforeAnswerOutcome }
            scheduleZone = s.scheduleZone
            catchUpMissed = s.catchUpMissed
            updateInterval = s.updateInterval
            menuBarStyle = s.menuBarStyle
            popoverLayout = s.popoverLayout
            simulation = s.simulation
            simSpeed = s.simSpeed
            lowPowerRules = s.lowPowerRules
            lastReportedLimit = s.lastReportedLimit
            notificationSettings = s.notificationSettings ?? NotificationSettings()
            notificationPlanner = s.notificationPlanner ?? NotificationPlanner()
            energyModeRules = s.energyModeRules ?? EnergyModeRules()
            energyModeSetHigh = s.energyModeSetHigh ?? false
            lowRuleBatteryBefore = s.lowRuleBatteryBefore
            helperPromptAnswered = s.helperPromptAnswered ?? false
        } else {
            defaults?.set(d, forKey: Self.unreadableStateKey)
        }
    }

    func save() {
        guard !isLoading, let defaults else { return }
        var controller = controller
        if realSettings != nil { controller.lastCalibrationCompleted = realCalibrationCompleted }
        let s = Stored(settings: realSettings ?? settings, controller: controller, tasks: tasks, taskLog: taskLog, catchUpMissed: catchUpMissed,
                       updateInterval: updateInterval,
                       showPercentInMenuBar: menuBarStyle == .iconAndPercent || menuBarStyle == .percentOnly,
                       menuBarStyle: menuBarStyle, popoverLayout: popoverLayout, simulation: simulation, simSpeed: simSpeed,
                       lowPowerRules: lowPowerRules, lastReportedLimit: lastReportedLimit,
                       notificationSettings: notificationSettings, notificationPlanner: notificationPlanner,
                       energyModeRules: energyModeRules == EnergyModeRules() ? nil : energyModeRules,
                       energyModeSetHigh: energyModeSetHigh ? true : nil,
                       lowRuleBatteryBefore: lowRuleBatteryBefore,
                       helperPromptAnswered: helperPromptAnswered ? true : nil,
                       scheduleZone: scheduleZone, schema: Stored.currentSchema)
        if let d = try? JSONEncoder().encode(s) { defaults.set(d, forKey: "plateau.state") }
    }

    /// `wholeHistory` false (the save every five minutes): only the samples `history.json` doesn't have yet.
    func persist(wholeHistory: Bool = true) {
        save()
        lastPersist = currentDate()
        if !wholeHistory, historyFileIsSound, unsavedHistory.count <= Self.recentHistoryLimit {
            if let url = recentHistoryURL, let d = try? JSONEncoder().encode(unsavedHistory) { try? d.write(to: url, options: .atomic) }
            return
        }
        guard let url = historyURL, let d = try? JSONEncoder().encode(realHistory),
              (try? d.write(to: url, options: .atomic)) != nil else { return }
        historyFileIsSound = true
        unsavedHistory = []
        if let recent = recentHistoryURL { try? FileManager.default.removeItem(at: recent) }
    }
}

/// Field-by-field decoding of the saved state: one field that no longer decodes (an older or newer
/// version's shape) falls back to its default instead of discarding every saved setting and task.
extension AppModel.Stored {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        settings = field(.settings, ChargeSettings())
        controller = field(.controller, ChargeController())
        // Entry by entry: one task or log line from another version is dropped, not the whole schedule.
        tasks = ((try? c.decodeIfPresent(LossyArray<ScheduledTask>.self, forKey: .tasks)) ?? nil)?.items ?? []
        taskLog = ((try? c.decodeIfPresent(LossyArray<ScheduleLogEntry>.self, forKey: .taskLog)) ?? nil)?.items ?? []
        catchUpMissed = field(.catchUpMissed, false)
        updateInterval = field(.updateInterval, 5.0)
        showPercentInMenuBar = field(.showPercentInMenuBar, true)
        menuBarStyle = field(.menuBarStyle, MenuBarStyle.migrated(showPercent: showPercentInMenuBar))
        popoverLayout = field(.popoverLayout, PopoverLayout())
        simulation = field(.simulation, false)
        simSpeed = field(.simSpeed, 60.0)
        lowPowerRules = field(.lowPowerRules, LowPowerRules())
        lastReportedLimit = (try? c.decodeIfPresent(AppModel.ReportedLimit.self, forKey: .lastReportedLimit)) ?? nil
        notificationSettings = (try? c.decodeIfPresent(NotificationSettings.self, forKey: .notificationSettings)) ?? nil
        notificationPlanner = (try? c.decodeIfPresent(NotificationPlanner.self, forKey: .notificationPlanner)) ?? nil
        energyModeRules = (try? c.decodeIfPresent(EnergyModeRules.self, forKey: .energyModeRules)) ?? nil
        energyModeSetHigh = (try? c.decodeIfPresent(Bool.self, forKey: .energyModeSetHigh)) ?? nil
        lowRuleBatteryBefore = (try? c.decodeIfPresent(EnergyMode.self, forKey: .lowRuleBatteryBefore)) ?? nil
        helperPromptAnswered = (try? c.decodeIfPresent(Bool.self, forKey: .helperPromptAnswered)) ?? nil
        scheduleZone = (try? c.decodeIfPresent(String.self, forKey: .scheduleZone)) ?? nil
        schema = (try? c.decodeIfPresent(Int.self, forKey: .schema)) ?? nil
    }
}

extension AppModel {
    /// True when the saved JSON holds more tasks or log entries than were decoded.
    static func droppedEntries(in data: Data, tasks: Int, log: Int) -> Bool {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return ((raw["tasks"] as? [Any])?.count ?? 0) > tasks || ((raw["taskLog"] as? [Any])?.count ?? 0) > log
    }
}

/// Decodes the elements that it can and skips the rest.
struct LossyArray<Element: Decodable>: Decodable {
    var items: [Element] = []
    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let item = try? c.decode(Element.self) { items.append(item) } else { _ = try c.decode(Skip.self) }
        }
    }
}
