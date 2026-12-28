import Foundation

/// One setup check, run in the helper: given a stop request and a progress log, it does its work,
/// restores whatever it changed, and says how it went. The daemon builds these from the CLI checks'
/// environments (`AdapterVerification`, `MacOSLimitVerification`, `PowerModeVerification`, a power
/// sample); tests pass closures.
typealias SetupCheck = (_ stop: StopRequest, _ log: @escaping (String) -> Void) -> SetupCheckOutcome

enum SetupCheckOutcome: Equatable {
    case passed(evidence: String)
    case failed(String)
    /// A condition wasn't met (charger unplugged, battery too low): nothing is wrong, try later.
    case refused(String)
    case stopped(String)
    /// Over, but macOS hasn't taken its original limit back yet; the helper keeps following it.
    case restoring(String)
}

extension SetupCheckOutcome {
    /// What an unplug in the middle of a check becomes: a condition not met, so the app tries again
    /// once the charger is back, never a failure.
    static let unplugged = SetupCheckOutcome.refused("plug in the charger first")

    /// The macOS-limit check's result as a setup record sees it.
    init(_ r: MacOSLimitVerification.Report) {
        switch r.outcome {
        case .pass:
            let form = r.form == .noLimit ? "no-limit form" : "limit-on form"
            self = .passed(evidence: "MCL preferences and charging response verified \(ISO8601DateFormatter().string(from: Date())) (\(form))")
        case .refused(let why): self = .refused(why)
        case .inconclusive(let why): self = why == MacOSLimitVerification.unpluggedNote ? Self.unplugged : .failed(why)
        case .interrupted(let why): self = .stopped(why)
        case .restoreFailed(let why): self = .failed("macOS's limit couldn't be put back (\(why)); Plateau keeps it on record to restore")
        // Unplugged while macOS takes the original back: the preferences already hold it, and on battery
        // macOS reports no limit, so following it would only end as "late". A condition, tried again.
        case .restoreUnconfirmed(let why) where why.hasPrefix(MacOSLimitVerification.unpluggedWhileRestoring):
            self = Self.unplugged
        case .restoreNotApplied(let why), .restoreUnconfirmed(let why): self = .restoring(why)
        }
    }

    /// The charger check's result as a setup record sees it.
    init(_ r: AdapterVerification.Report) {
        switch r.outcome {
        case .pass: self = .passed(evidence: "charger switched off and back on, battery response verified \(ISO8601DateFormatter().string(from: Date()))")
        case .refused(let why): self = .refused(why)
        case .inconclusive(let why): self = why == AdapterVerification.disconnectedNote ? Self.unplugged : .failed(why)
        case .interrupted(let why): self = .stopped(why)
        case .restoreFailed(let bytes):
            self = .failed("the charger key didn't read back as on after the check (\(bytes.map(hex) ?? "unreadable")); Plateau keeps it on record to restore")
        }
    }
}

/// Runs consented setup checks one at a time and switches on what passes
/// (docs/superpowers/specs/2026-12-22-one-password-setup-design.md, "The helper runs checks").
///
/// Thread-safe: the service calls it from its queue while a check runs on the thread `start` provides,
/// so its own state sits behind a lock. `policyGeneration` goes up whenever the policy file changes here
/// or a check ends (it ran with its own controller, so the rollback record may have changed); the
/// service then reloads its controller's policy and record on its own queue.
final class SetupCheckRunner: @unchecked Sendable {
    static let checkRunning = "A setup check is running on this Mac"
    static let noConsent = "You haven't agreed to setup checks on this Mac. Install the helper from Plateau to agree."
    /// One start per feature per hour, unless macOS changed in between (spec, Security).
    static let startGap: TimeInterval = 3600
    static let keptLines = 200

    let store: SetupStore
    let helperSource: String
    private let checks: [SetupFeature: SetupCheck]
    private let clock: () -> Date
    private let start: (@escaping () -> Void) -> Void
    private let lock = NSLock()
    private var _stamp: String
    private var current: (check: RunningCheck, stop: StopRequest)?
    private var lastStarts: [SetupFeature: (at: Date, stamp: String)] = [:]
    private var _policyGeneration = 0
    /// What the end of a check couldn't save (a full disk, say): the switch-off of a feature whose check
    /// didn't pass, and records. In force all the same until saved: the service keeps the feature off
    /// (`heldOff`), `status` shows the record, and `saveWhatWasntSaved` tries again at the service's next
    /// look. A restart of the helper before then loses them.
    private var unsavedOff: Set<SetupFeature> = []
    private var unsavedRecords: [SetupFeature: CheckRecord] = [:]
    /// Held while a check's end, or a retry of what it couldn't save, writes its files, so a retried
    /// switch-off can't land after a newer pass of the same feature.
    private let saving = NSLock()

    /// `start` runs a check's work: the daemon on a background thread, tests inline or later.
    init(store: SetupStore, checks: [SetupFeature: SetupCheck], stamp: String, helperSource: String,
         clock: @escaping () -> Date, start: @escaping (@escaping () -> Void) -> Void) {
        self.store = store
        self.checks = checks
        self._stamp = stamp
        self.helperSource = helperSource
        self.clock = clock
        self.start = start
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// This Mac's `MachineIdentity.stamp`; a change (a macOS update) lifts the hourly limit.
    var stamp: String {
        get { locked { _stamp } }
        set { locked { _stamp = newValue } }
    }

    var running: RunningCheck? { locked { current?.check } }
    /// Wall-clock time, as the records use (the service's own `now` is monotonic in the daemon).
    var now: Date { clock() }
    var policyGeneration: Int { locked { _policyGeneration } }
    /// Features whose check didn't pass but whose switch-off couldn't be saved yet: off all the same.
    var heldOff: Set<SetupFeature> { locked { unsavedOff } }

    /// A feature's last result: one that couldn't be saved yet, else the one on disk.
    func record(_ f: SetupFeature) -> CheckRecord? { locked { unsavedRecords[f] } ?? store.record(f) }

    /// Starts `f`'s check. Returns nil once started, otherwise why not.
    func run(_ f: SetupFeature) -> String? {
        guard let consent = store.consent() else { return Self.noConsent }
        guard consent.features.contains(f) else {
            return "\(f.rawValue) isn't among the checks you agreed to when the helper was installed."
        }
        guard let check = checks[f] else { return "This helper has no check for \(f.rawValue)." }
        let now = clock()
        let started: Result<StopRequest, RunRefusal> = locked {
            if current != nil { return .failure(RunRefusal(why: Self.checkRunning)) }
            if let last = lastStarts[f], last.stamp == _stamp,
               (0..<Self.startGap).contains(now.timeIntervalSince(last.at)) {   // negative: the clock was set back
                return .failure(RunRefusal(why: "This check was started less than an hour ago. It can run again an hour after it started."))
            }
            let stop = StopRequest()
            current = (RunningCheck(feature: f, startedAt: now), stop)
            lastStarts[f] = (now, _stamp)
            return .success(stop)
        }
        let stop: StopRequest
        switch started {
        case .success(let s): stop = s
        case .failure(let r): return r.why
        }
        start { [self] in
            let outcome = check(stop) { [self] line in append(line) }
            finish(f, outcome)
        }
        return nil
    }

    /// Asks the running check to stop: it restores first, then ends as stopped with this reason.
    func stop(why: String) { locked { current?.stop }?.request(why) }

    private func append(_ line: String) {
        locked {
            guard current != nil else { return }
            current?.check.lines.append(line)
            if let n = current?.check.lines.count, n > Self.keptLines {
                current?.check.lines.removeFirst(n - Self.keptLines)
            }
        }
    }

    private func finish(_ f: SetupFeature, _ outcome: SetupCheckOutcome) {
        saving.lock()
        defer { saving.unlock() }
        let (lines, stamp) = locked { (current?.check.lines ?? [], _stamp) }
        var record = CheckRecord(feature: f, result: .failed, stamp: stamp, checkVersion: f.checkVersion,
                                 helperSource: helperSource, finishedAt: clock(), lines: lines)
        switch outcome {
        case .passed(let evidence):
            record.result = .passed
            do {
                try store.enable(f, evidence: evidence, stamp: stamp)
                locked { unsavedOff.remove(f); _policyGeneration += 1 }
            } catch {
                record.result = .failed
                record.detail = "The check passed, but the setting couldn't be saved (\(error))."
            }
        case .failed(let why):
            record.detail = why
            switchOffAfterFailure(f)
        case .refused(let why): record.result = .refused; record.detail = why
        case .stopped(let why): record.result = .stopped; record.detail = why
        case .restoring(let why): record.result = .restoring; record.detail = why
        }
        saveRecord(record)
        // The check ran with its own controller: the service re-reads the record (and the policy).
        locked { current = nil; _policyGeneration += 1 }
    }

    /// Undoes the feature's change (`undo`), then turns its policy entry off and marks it "switched off
    /// by you". Nothing is switched off if the undo fails. Consent stays. Returns why not, or nil.
    func switchOff(_ f: SetupFeature, undo: () -> Bool) -> String? {
        if running?.feature == f { return "That feature's check is running. Stop it first." }
        guard undo() else {
            return "Plateau couldn't undo its \(f.rawValue) change, so the feature stays on. Try again, or reset the helper."
        }
        do { try store.disable(f) } catch { return "The setting couldn't be saved (\(error))." }
        locked { unsavedOff.remove(f); _policyGeneration += 1 }
        var record = self.record(f) ?? CheckRecord(feature: f, result: .stopped, detail: "Switched off by you",
                                                    stamp: stamp, checkVersion: f.checkVersion,
                                                    helperSource: helperSource, finishedAt: clock())
        record.switchedOffByYou = true
        saveRecord(record)
        return nil
    }

    func status() -> SetupStatus {
        var s = store.status(running: running)
        let unsaved = locked { unsavedRecords }
        for i in s.features.indices { if let r = unsaved[s.features[i].feature] { s.features[i].record = r } }
        return s
    }

    /// A check that ended `.restoring` is over once macOS has its limit back: recorded as failed with `detail`.
    /// One that only ran out of time while the battery's percentage stood still (a busy Mac charges slowly)
    /// showed no fault, so it counts as cut short and runs again later.
    func restoreFollowed(_ f: SetupFeature, detail: String) {
        guard var record = self.record(f), record.result == .restoring else { return }
        let ranOut = record.detail?.contains(MacOSLimitVerification.noPercentChange) == true
        record.result = ranOut ? .stopped : .failed
        record.detail = detail
        saving.lock()
        defer { saving.unlock() }
        saveRecord(record)
        if !ranOut { switchOffAfterFailure(f) }
    }

    // MARK: The limit on trial

    /// Whether macOS's Charge Limit may be switched on before its check has passed on this Mac and build,
    /// and whether it passed on an earlier build (nil: no). After an install: nothing says it doesn't
    /// work. After a macOS update: only where it was on. Never over a failure, a limit macOS didn't keep, or
    /// the person's own switch-off or stop.
    static func trialDue(policy: WritePolicy?, record: CheckRecord?, stamp: String) -> Bool? {
        let f = SetupFeature.macOSChargeLimit
        if policy?.trial[f.rawValue]?.stamp == stamp { return nil }
        if let record {
            if record.switchedOffByYou { return nil }
            switch record.result {
            case .failed, .restoring: return nil
            case .passed: if record.stillCounts(stamp: stamp) || policy?.macOSChargeLimit != true { return nil }
            case .refused: if record.detail == CheckRecord.limitNotKept { return nil }
            case .stopped: if record.detail == CheckRecord.stoppedByYou { return nil }
            }
        }
        guard let policy, policy.macOSChargeLimit else { return false }
        let passedOn = policy.verifiedOn[f.rawValue]
        // On for this build already, or its check has changed since: the new check decides.
        guard passedOn != stamp, (policy.checkVersions[f.rawValue] ?? 1) == f.checkVersion else { return nil }
        return passedOn.map { MachineIdentity.isOtherBuild($0, of: stamp) } ?? false
    }

    /// Starts the limit's trial where one is due and the person agreed to its check. Called as the helper
    /// starts, which every install and every macOS update brings.
    func beginTrialIfDue() {
        let f = SetupFeature.macOSChargeLimit, stamp = stamp
        guard running == nil, store.consent()?.features.contains(f) == true,
              let passedBefore = Self.trialDue(policy: store.policyAsWritten(), record: record(f), stamp: stamp) else { return }
        saving.lock()
        defer { saving.unlock() }
        guard (try? store.beginTrial(f, .init(stamp: stamp, since: clock().timeIntervalSince1970, passedBefore: passedBefore))) != nil else { return }
        locked { _policyGeneration += 1 }
    }

    /// Ends the limit's trial. Held: recorded as a pass on this build. Not held (nil evidence): off, and
    /// recorded so that Plateau runs the check itself. Nothing changes if a pass can't be saved: it stays on trial.
    func endTrial(evidence: String?, lines: [String]) {
        guard running == nil else { return }
        let f = SetupFeature.macOSChargeLimit
        saving.lock()
        defer { saving.unlock() }
        if let evidence {
            guard (try? store.enable(f, evidence: evidence, stamp: stamp)) != nil else { return }
            locked { _policyGeneration += 1 }
        } else {
            switchOffAfterFailure(f)
        }
        saveRecord(CheckRecord(feature: f, result: evidence == nil ? .refused : .passed,
                               detail: evidence == nil ? CheckRecord.limitNotKept : CheckRecord.confirmedInUse,
                               stamp: stamp, checkVersion: f.checkVersion, helperSource: helperSource, finishedAt: clock(), lines: lines))
    }

    /// Tries again to save what the end of a check couldn't (`unsavedOff`, `unsavedRecords`).
    func saveWhatWasntSaved() {
        guard locked({ !unsavedOff.isEmpty || !unsavedRecords.isEmpty }) else { return }
        saving.lock()
        defer { saving.unlock() }
        for f in locked({ unsavedOff }) where (try? store.disable(f)) != nil {
            locked { unsavedOff.remove(f); _policyGeneration += 1 }
        }
        for r in locked({ Array(unsavedRecords.values) }) { saveRecord(r) }
    }

    /// Saves a record, or keeps it to show and to save later.
    private func saveRecord(_ r: CheckRecord) {
        let saved = (try? store.save(r)) != nil
        locked { unsavedRecords[r.feature] = saved ? nil : r }
    }

    /// A feature whose check didn't pass is off, whatever was on before (an older pass, a hand-written
    /// policy): the row says "Didn't pass", and the policy agrees. The check has already undone its own
    /// change; anything it couldn't undo stays on record for the rollback. A switch-off that can't be
    /// saved is held (`heldOff`) until it can.
    private func switchOffAfterFailure(_ f: SetupFeature) {
        let saved = (try? store.disable(f)) != nil
        locked {
            if saved { unsavedOff.remove(f) } else { unsavedOff.insert(f) }
            _policyGeneration += 1
        }
    }

    private struct RunRefusal: Error { let why: String }
}
