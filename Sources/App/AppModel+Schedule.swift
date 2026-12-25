import Foundation

/// Scheduled tasks: running them, logging what came of them, and what the form says beforehand.
extension AppModel {
    var scheduler: Scheduler {
        var calendar = Calendar.current
        calendar.timeZone = currentTimeZone
        return Scheduler(calendar: calendar)
    }
    private var currentTimeZone: TimeZone { hooks?.timeZone?() ?? .current }

    /// The Mac's time zone changed since the tasks' times were last looked at: they keep their time of day.
    func followTimeZone() {
        // The app keeps the zone it first read until this (measured: under 0.1 ms).
        if hooks == nil { NSTimeZone.resetSystemTimeZone() }
        let zone = currentTimeZone
        guard scheduleZone != zone.identifier else { return }
        if let old = scheduleZone.flatMap(TimeZone.init(identifier:)) { tasks = tasks.map { $0.moved(from: old, to: zone) } }
        scheduleZone = zone.identifier
        save()
    }

    func runSchedule(now: Date) {
        let scheduler = scheduler
        var changed = false
        // In the order they were due, not the order they were added: of two limits caught up together, the
        // later one is the one that stands.
        let due = tasks.indices.compactMap { i in
            let (updated, disposition) = scheduler.evaluate(tasks[i], now: now, catchUpMissed: catchUpMissed)
            return disposition.map { (index: i, task: updated, disposition: $0) }
        }.sorted { ($0.disposition.occurrence, $0.index) < ($1.disposition.occurrence, $1.index) }
        // All marked as handled first: an action can run a tick, and with it this, before the next one's turn.
        for d in due { tasks[d.index] = d.task }
        for (_, updated, disposition) in due {
            changed = true
            switch disposition {
            case .run(let occ):
                // An outcome the helper decides later replaces the first one in the log ("Done" was written
                // before the helper answered). A reply can come before the entry exists.
                var settled: String?
                var entryID: UUID?
                let outcome = perform(updated.action) { [weak self] final in
                    guard let self else { return }
                    guard let id = entryID, let i = self.taskLog.firstIndex(where: { $0.id == id }) else { settled = final; return }
                    self.taskLog[i].outcome = final
                    self.save()
                }
                entryID = log(updated, occurrence: occ, outcome: settled ?? outcome)
            case .skip(let occ):
                log(updated, occurrence: occ, outcome: "Missed (Mac asleep, app not running or time zone changed)")
            }
        }
        if changed { save() }
    }

    @discardableResult
    private func log(_ t: ScheduledTask, occurrence: Date, outcome: String) -> UUID {
        let entry = ScheduleLogEntry(taskID: t.id, action: t.action, occurrence: occurrence, ranAt: currentDate(), outcome: outcome)
        taskLog.insert(entry, at: 0)
        if taskLog.count > 200 { taskLog.removeLast(taskLog.count - 200) }
        return entry.id
    }

    static let sentToHelperOutcome = "Sent to the helper; waiting for its answer"
    /// What a log entry still waiting becomes when Plateau opens again: no answer comes any more.
    static let quitBeforeAnswerOutcome = "Plateau quit before the helper answered"

    /// Runs a scheduled action and returns its outcome. Where the helper decides (macOS's Charge Limit),
    /// that first outcome says so and `settle` later gets the final one.
    @discardableResult
    func perform(_ action: ScheduleAction, settle: ((String) -> Void)? = nil) -> String {
        if action == .pauseCharging {
            if controller.pausedAt != nil { return "Skipped: charging is already paused." }
            if let why = startPause() { return "Skipped: \(why.lowercasedFirst)." }
            if simulation { return "Done" }
            pauseSettle = settle        // logged as done once macOS's limit is really changed
            settlePause()
            return Self.sentToHelperOutcome
        }
        if canSetMacOSLimit {
            switch action {
            case .setChargeLimit(let v):
                let doneText = v < LimitInput.macOSRange.lowerBound
                    ? "Set macOS's Charge Limit to \(LimitInput.macOSRange.lowerBound)% (the lowest Plateau sets)" : "Done"
                setMacOSLimit(v) { result in
                    switch result {
                    case .done: settle?(doneText)
                    case .changedElsewhere: settle?("Skipped: macOS's Charge Limit was changed elsewhere meanwhile")
                    case .refused: settle?("Failed: macOS's Charge Limit wasn't changed")
                    case .noAnswer: settle?("The helper didn't answer in time; macOS's Charge Limit may not have changed")
                    }
                }
                return Self.sentToHelperOutcome
            default: break
            }
        } else if limitHeldByMacOS {
            switch action {
            case .setChargeLimit:
                return "Skipped: macOS's Charge Limit (\(limitInForce)%) sets the limit on this Mac. Change it in System Settings → Battery → Charging."
            default: break
            }
        }
        if case .startCalibration = action, !calibrationBlockers.isEmpty {
            return "Skipped: \(calibrationBlockers.joined(separator: "; "))"
        }
        switch action {
        case .setChargeLimit(let v): settings.chargeLimit = v
        case .startCalibration: startCalibration()
        case .topUp:
            if controller.topUpActive, controller.pausedAt != nil { stopPause() }     // paused: it goes on
            if let why = startTopUp() { return "Skipped: \(why.lowercasedFirst)." }
        case .pauseCharging: return "Done"      // answered above
        case .dischargeTo(let v):
            if let why = startDischarge(to: v) { return "Skipped: \(why.lowercasedFirst)." }
        case .lowPowerMode(let on):
            // Through the helper: logged when it answers, not before.
            if !simulation && canSwitchLowPowerMode {
                setLowPowerMode(on) { why in settle?(why.map { "Failed: Low Power Mode wasn't changed: \($0)" } ?? "Done") }
                return Self.sentToHelperOutcome
            }
            setLowPowerMode(on)
        }
        let needs = ScheduleActionKind(action).feature
        if !isUsable(needs) { return "Ran, but not enforced on this Mac (\(unavailableReason(needs).short.lowercasedFirst))" }
        return "Done"
    }

    /// What a task with this action would do on this Mac as things stand, when that isn't simply what
    /// it says: shown under the schedule form before the task is added. Mirrors `perform(_:)`.
    func scheduleHint(for action: ScheduleAction) -> String? {
        if canSetMacOSLimit {
            switch action {
            case .setChargeLimit(let v) where v < LimitInput.macOSRange.lowerBound:
                let lowest = LimitInput.macOSRange.lowerBound
                return "Plateau sets macOS's Charge Limit no lower than \(lowest)%, so this would set \(lowest)%."
            default: break
            }
        } else if limitHeldByMacOS {
            switch action {
            case .setChargeLimit:
                return "macOS's Charge Limit (\(limitInForce)%) sets the limit on this Mac, so this task would be skipped. Change it in System Settings → Battery → Charging."
            default: break
            }
        }
        if case .startCalibration = action, let why = calibrationBlocker {
            return "As things stand this would be skipped: \(why.lowercasedFirst)."
        }
        // Top up and discharge pass the same check as their buttons: where the feature can't be used
        // here, a run is skipped (not logged as run).
        switch action {
        case .pauseCharging:
            return canUse(.pauseCharging) ? "Charging stays paused \(Self.pauseLasts)."
                : "As things stand this would be skipped: \(unavailableReason(.pauseCharging).full.lowercasedFirst)."
        case .topUp where !canUse(.topUp):
            return "As things stand this would be skipped: \(unavailableReason(.topUp).full.lowercasedFirst)."
        case .dischargeTo where !canUse(.discharge):
            return "As things stand this would be skipped: \(unavailableReason(.discharge).full.lowercasedFirst)."
        default: break
        }
        let needs = ScheduleActionKind(action).feature
        if !isUsable(needs) {
            // The same few words as the form's menu.
            return "This Mac can't carry this out as things stand (\(unavailableReason(needs).short.lowercasedFirst)): it would be logged as run but not enforced."
        }
        return nil
    }

    func addTask(_ t: ScheduledTask) {
        followTimeZone()    // first, or a time chosen in the new zone would be moved as well
        tasks.append(countingFromNow(t))
        save()
    }
    func deleteTask(_ id: UUID) { tasks.removeAll { $0.id == id }; save() }
    func setTask(_ id: UUID, enabled: Bool) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].enabled = enabled
        if enabled { tasks[i] = countingFromNow(tasks[i]) }
        save()
    }

    /// A task counts from when it's added or switched on: times gone by before that weren't missed, so
    /// they're neither logged as missed nor caught up on. One still on time (`Scheduler.grace`) runs.
    private func countingFromNow(_ task: ScheduledTask) -> ScheduledTask {
        let scheduler = scheduler
        guard let past = scheduler.latestOccurrence(of: task, after: task.lastHandledOccurrence,
                                                    upTo: currentDate().addingTimeInterval(-scheduler.grace)) else { return task }
        var t = task
        t.lastHandledOccurrence = past
        return t
    }
}
