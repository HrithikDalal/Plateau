import Foundation

/// The daemon's decisions, without sockets, signals, `exit`, IOKit registration or `pmset`, so tests
/// can drive every path against a fake SMC. Not thread-safe: the daemon calls it from one serial queue.
final class HelperService {
    let controller: SMCController?
    /// What the app last asked for (before the policy).
    private(set) var requested = AppliedState.safeDefault
    /// The last successful `apply` from the app in control (or from any app while none is). Only that
    /// feeds the watchdog: a status poll, a refused request or another command (from a script, or a
    /// second copy of Plateau that isn't re-sending a state) doesn't keep a discharge alive after the
    /// controlling app dies. A second copy that does send `apply` as the same user is, to the helper,
    /// the same app.
    private(set) var lastContact: Date
    /// The user whose app holds a non-default state in force. With fast user switching, another
    /// user's copy of Plateau may read status or reset to defaults, but not change the hardware,
    /// until the holder's app goes quiet past the heartbeat timeout.
    private(set) var holder: UInt32?
    private let sink: (String) -> Void
    /// The clock for holding back repeated log lines (tests set it).
    var clock: () -> Date = Date.init
    private var repeats = RepeatLimiter()
    /// A fallback that keeps failing would otherwise log every 15 s watchdog tick, and the log isn't rotated.
    private func log(_ s: String) { if let line = repeats.admit(s, now: clock()) { sink(line) } }
    /// A setting the app asked for and the helper made: always written, never held back as a repeat, so
    /// the log's last value is the real one.
    private func logChange(_ s: String) { sink(s) }
    /// Waits between recovery attempts (the daemon sleeps; tests don't).
    private let pause: (TimeInterval) -> Void
    /// False when the daemon couldn't register for sleep notifications. Then nothing would switch the
    /// charger back on before the Mac sleeps, so switching it off is refused.
    var sleepGuardAvailable = true
    /// Starts one `powermetrics` run (`PowerMetrics.run`) and hands its outcome back on this service's
    /// queue. The daemon runs it off the queue, so no request, watchdog or sleep handling waits for it;
    /// tests hand back at once. The default refuses: nothing runs unless the daemon wires it.
    typealias PowerMetricsLauncher = (@escaping (Result<Data, Error>) -> Void) -> Void
    private let runPowerMetrics: PowerMetricsLauncher
    /// Runs `pmset <-b|-c> powermode <0|1|2>` and returns its exit status. Injected: tests never reach pmset.
    private let setEnergyMode: (EnergyMode, PowerSourceScope) throws -> Int32
    private(set) var power = PowerSampleCache()
    /// Runs the setup checks the person agreed to at install (nil: none here, as in most tests).
    let setup: SetupCheckRunner?
    /// `pmset -g battlimit`, for following a limit check's restore.
    private let readLimit: () -> SystemChargeLimit
    /// The battery and the charger's input in watts, for the limit's trial.
    private let readBattery: () -> BatterySnapshot?
    private let inputPower: () -> Double?
    private var trialWatch: LimitTrialWatch?
    private var lastTrialLook: Date?
    /// The runner's `policyGeneration` last reloaded into the controller.
    private var policySeen = 0

    /// Recovery that must not give up after one try: before sleep, and on SIGTERM.
    static let sleepRetries = 5, sleepRetryDelay: TimeInterval = 0.4        // about 2 s of a ~30 s window
    static let terminateRetries = 10, terminateRetryDelay: TimeInterval = 0.5 // about 5 s of launchd's 30 s

    init(controller: SMCController?, now: Date,
         log: @escaping (String) -> Void = { _ in },
         pause: @escaping (TimeInterval) -> Void = { _ in },
         runPowerMetrics: @escaping PowerMetricsLauncher = { $0(.failure(HelperError.unsupported("powermetrics isn't wired here"))) },
         setEnergyMode: @escaping (EnergyMode, PowerSourceScope) throws -> Int32 = { _, _ in throw HelperError.unsupported("pmset isn't wired here") },
         setup: SetupCheckRunner? = nil,
         readLimit: @escaping () -> SystemChargeLimit = { SystemChargeLimit(.unknown("battlimit isn't wired here")) },
         readBattery: @escaping () -> BatterySnapshot? = { nil },
         inputPower: @escaping () -> Double? = { nil }) {
        self.readBattery = readBattery
        self.inputPower = inputPower
        self.setup = setup
        self.readLimit = readLimit
        self.runPowerMetrics = runPowerMetrics
        self.setEnergyMode = setEnergyMode
        self.controller = controller
        self.lastContact = now
        self.sink = log
        self.pause = pause
    }

    /// At start-up: never inherit a changed state across a crash, restart or reboot.
    func start() {
        guard let controller else { log("SMC unavailable"); return }
        controller.rollBack(why: "startup")
        for line in controller.unrecordedChanges() { log("WARNING: \(line)") }
        setup?.beginTrialIfDue()
        syncPolicy()
        log("started; \(controller.policyNote) probe: adapter=\(controller.probe.adapterControl?.rawValue ?? "none")")
    }

    /// Every fallback is the Mac's defaults: whatever the record lists goes back.
    private func restore(why: String) {
        controller?.rollBack(why: why)
    }

    // MARK: Requests

    static let otherUserInControl = "Another user's Plateau is controlling the battery right now."

    /// What a request comes to once it has been decided on the daemon's queue: its reply, or an Energy
    /// Mode change to make off the queue (`pmset` can take over a second).
    enum Step { case reply(HelperResponse), energyMode(EnergyMode, PowerSourceScope) }

    /// The one route every request takes, in the daemon and in tests. `onQueue` runs a block on the
    /// queue that owns the helper's state: the request is decided there and its reply is built there,
    /// but an Energy Mode change's `pmset` runs between the two, off the queue, so the watchdog, the
    /// battery floor, sleep handling and the SIGTERM rollback never wait for it.
    func handle(_ req: HelperRequest, from uid: UInt32?, now: @escaping () -> Date, onQueue: (() -> Step) -> Step) -> HelperResponse {
        switch onQueue({ self.begin(req, from: uid, now: now()) }) {
        case .reply(let reply): return reply
        case .energyMode(let mode, let scope):
            let outcome = Result { try setEnergyMode(mode, scope) }
            guard case .reply(let reply) = onQueue({ .reply(self.energyModeReply(mode, scope, outcome)) }) else {
                return HelperResponse(ok: false, error: "Energy Mode reply missing")
            }
            return reply
        }
    }

    /// `handle` with no queue to hop to: for tests, and anything already on the state queue.
    /// `uid` is the caller's user ID from the socket (nil when unknown, as in single-user tests).
    func process(_ req: HelperRequest, from uid: UInt32? = nil, now: Date) -> HelperResponse {
        handle(req, from: uid, now: { now }, onQueue: { $0() })
    }

    private func begin(_ req: HelperRequest, from uid: UInt32?, now: Date) -> Step {
        guard req.command == .setEnergyMode else { return .reply(decide(req, from: uid, now: now)) }
        switch energyModeGate(req, uid: uid, now: now) {
        case .refuse(let why): return .reply(pmsetReply(.failure(HelperError.unsupported(why))))
        case .run(let mode, let scope): return .energyMode(mode, scope)
        }
    }

    private func decide(_ req: HelperRequest, from uid: UInt32?, now: Date) -> HelperResponse {
        // A holder whose app went quiet past the heartbeat timeout loses control, and what it held is
        // undone first, exactly as the watchdog would: another user's request must never quietly
        // inherit, or keep alive, a state nobody is supervising.
        if holder != nil, now.timeIntervalSince(lastContact) > HelperIPC.heartbeatTimeout { heartbeatLost() }
        // While someone holds control, a caller who isn't them (or can't be identified) is "another user".
        let isOtherUser = holder != nil && holder != uid
        guard let controller else { return HelperResponse(ok: false, error: "SMC unavailable") }
        // Act under the policy as the setup runner last left it (a failed check switches its feature off
        // on its own thread), not the one from before.
        syncPolicy()
        func reply(ok: Bool = true, error: String? = nil, refused: [String]? = nil) -> HelperResponse {
            syncPolicy()
            return HelperResponse(ok: ok, error: error, probe: controller.probe, applied: controller.current,
                                  policy: controller.policy, policyNote: controller.policyNote, refused: refused,
                                  macOSLimitChanged: controller.macOSLimitChanged,
                                  macOSLimitPrefs: setup?.running == nil ? controller.macOSLimitPrefs : nil)
        }
        func setupReply(_ why: String?) -> HelperResponse {
            var r = why.map { reply(ok: false, error: $0) } ?? reply()
            r.setup = setup?.status()
            return r
        }
        // While a setup check runs it owns the hardware: nothing else changes the charge state.
        let checking = setup?.running != nil
        switch req.command {
        case .apply, .setMacOSLimit, .restoreMacOSLimit:
            if checking { return reply(ok: false, error: SetupCheckRunner.checkRunning) }
        default: break
        }
        switch req.command {
        case .status:
            return reply()
        case .reset:
            // Always allowed, from anyone: it only moves back to the Mac's defaults. A running setup
            // check is asked to stop first; it restores what it changed itself.
            setup?.stop(why: "Plateau was reset")
            requested = .safeDefault
            holder = nil
            restore(why: "requested")
            // The app's reset leaves macOS's Charge Limit alone by design (only --reset restores it).
            let still = controller.outstandingChanges.filter { $0 != Mechanism.macOSLimit.rawValue }
            return still.isEmpty ? reply() : reply(ok: false, error: Self.resetIncomplete(still))
        case .apply:
            guard var state = req.state else { return reply(ok: false, error: "Missing state") }
            if isOtherUser { return reply(ok: false, error: Self.otherUserInControl) }
            var held: [String] = []
            if !state.adapterEnabled && !sleepGuardAvailable {
                state.adapterEnabled = true
                held.append("disable adapter (no sleep notifications, so nothing could switch the charger back on before sleep)")
            }
            let goingToSleep = sleepLatched(now: now)
            if !state.adapterEnabled && goingToSleep {
                state.adapterEnabled = true
                held.append(Self.goingToSleep)
            }
            do {
                let refused = try controller.apply(state)
                requested = state
                holder = controller.current == .safeDefault ? nil : uid
                lastContact = now
                // A request that was waiting behind the sleep notification: make sure again, whatever it
                // asked for, that the charger is on before the Mac sleeps.
                if goingToSleep, !controller.prepareForSleep() {
                    log("ERROR: a request arrived while the Mac was going to sleep and the charger could not be confirmed on")
                }
                return reply(refused: held + refused)
            } catch {
                // Back to defaults, and forget the request so the watchdog doesn't re-apply it.
                requested = .safeDefault
                holder = nil
                controller.rollBack(why: "apply failed")
                return reply(ok: false, error: "\(error)")
            }
        case .setMacOSLimit:
            if isOtherUser { return reply(ok: false, error: Self.otherUserInControl) }
            guard let percent = req.macOSLimit else { return reply(ok: false, error: "Missing value") }
            do {
                let before = controller.macOSLimitPrefs?.limitOn
                try controller.setMacOSLimit(percent, onlyOver: req.macOSLimitOnlyOver)
                if before != percent { currentTrialWatch(controller)?.wrote(percent) }
                logChange("macOS charge limit set to \(percent)%")
                return reply()
            } catch HelperError.changedElsewhere {
                log("macOS charge limit changed elsewhere; not set to \(percent)%")
                var r = reply(ok: false, error: HelperError.changedElsewhere.description)
                r.macOSLimitChangedElsewhere = true
                return r
            } catch {
                // setMacOSLimit has already undone its own write, if it made one; nothing older is touched.
                // A number out of range isn't logged: a new one each time would never count as a repeat.
                let value = MCLValues.allowedRange.contains(percent) ? "\(percent)%" : "a value out of range"
                log("setting macOS charge limit to \(value) failed: \(error)")
                return reply(ok: false, error: "\(error)")
            }
        case .setEnergyMode:
            // Never reached: `begin` takes Energy Mode requests itself, since their work runs off the queue.
            return reply(ok: false, error: "Energy Mode requests go through handle")
        case .powerSample:
            // Read-only, so anyone allowed on the socket may ask, but only with the policy switch on.
            guard controller.policy.powerMetrics else { return reply(ok: false, error: Self.powerMetricsDisabled) }
            if power.startIfDue(now: now) {
                runPowerMetrics { [weak self] result in
                    guard let self else { return }
                    self.power.finish(result)
                    if let why = self.power.lastFailure { self.log("power sample failed: \(why)") }
                }
            }
            // No sample: say why, if the last run failed, so the app can show it.
            guard let sample = power.current(now: now) else {
                return power.lastFailure.map { reply(ok: false, error: "No power sample: \($0)") } ?? reply()
            }
            var r = reply()
            r.powerSample = sample
            return r
        case .runCheck, .stopCheck, .checkStatus, .switchOff:
            guard let setup else { return reply(ok: false, error: Self.setupUnavailable) }
            // While a check runs, `apply` is refused, so the app's setup requests (its checkStatus polls)
            // are what show it's still there; the check itself never counts as contact. With no check
            // running only `apply` counts (SAFETY §3): a script polling here keeps nothing alive.
            if !isOtherUser, checking { lastContact = now }
            switch req.command {
            case .runCheck:
                guard let f = req.setupFeature else { return setupReply("Missing feature") }
                if isOtherUser { return setupReply(Self.otherUserInControl) }
                // As `apply` refuses to switch the charger off: a check started now could be frozen by
                // sleep halfway, with nothing awake to restore it.
                if sleepLatched(now: now) { return setupReply(Self.checkWaitsForWake) }
                if !sleepGuardAvailable { return setupReply(Self.checkNeedsSleepGuard) }
                let changed = controller.outstandingChanges(ignoringMacOSLimit: true)
                if !changed.isEmpty, !checking {
                    return setupReply("Plateau has a change in force (\(changed.joined(separator: ", "))). Checks run once it's undone.")
                }
                let why = setup.run(f)
                if why == nil { lastContact = now }     // the request that starts a check counts too
                return setupReply(why)
            case .stopCheck:
                setup.stop(why: req.appQuitting == true ? CheckRecord.stoppedByQuitting : CheckRecord.stoppedByYou)
                return setupReply(nil)
            case .switchOff:
                guard let f = req.setupFeature else { return setupReply("Missing feature") }
                return setupReply(setup.switchOff(f) { undoForSwitchOff(f, controller) })
            default:
                return setupReply(nil)
            }
        case .restoreMacOSLimit:
            if isOtherUser { return reply(ok: false, error: Self.otherUserInControl) }
            guard controller.macOSLimitChanged else { return reply() }
            switch controller.restoreMacOSLimit() {
            case .restored?, nil: return reply()
            case .leftAsIs(let why)?: return reply(ok: false, error: "Left as is: \(why)")
            case .failed?: return reply(ok: false, error: "macOS's Charge Limit couldn't be put back; the record is kept for --reset")
            }
        }
    }

    static let setupUnavailable = "Setup checks aren't available in this helper."
    static let checkWaitsForWake = "The Mac is going to sleep. The check can run once it's awake."
    static let checkNeedsSleepGuard = "The helper isn't getting sleep notifications, so nothing could undo a check before sleep. Checks are held back."
    /// How long sleep and shutdown wait for a stopped check to restore before restoring themselves
    /// (about a third of the ~30 s macOS and launchd allow).
    static let checkStopWaitOnSleep: TimeInterval = 10, checkStopWaitOnTerminate: TimeInterval = 15
    static let checkStopPoll: TimeInterval = 0.2
    /// How often a limit check's restore is followed after the check ended.
    static let restoreFollowSeconds: TimeInterval = 60
    private var lastRestoreFollow: Date?

    /// Stops a running setup check and waits for it to restore and end, up to `limit`.
    private func stopSetupCheck(why: String, waitingUpTo limit: TimeInterval) {
        guard let setup, setup.running != nil else { return }
        setup.stop(why: why)
        var waited: TimeInterval = 0
        while setup.running != nil, waited < limit {
            pause(Self.checkStopPoll)
            waited += Self.checkStopPoll
        }
        if setup.running != nil { log("setup check still running \(Int(limit)) s after \(why); restoring anyway") }
    }

    /// Once a minute after a limit check ended `.restoring`, put its restore back if needed and
    /// look whether macOS has taken it. When it has, the record ends as failed: the check didn't show
    /// what it needed in time, so it isn't a pass.
    private func followCheckRestore(_ controller: SMCController) {
        guard let setup, setup.running == nil, let record = setup.record(.macOSChargeLimit),
              record.result == .restoring else { lastRestoreFollow = nil; return }
        let now = setup.now   // the record's clock, not the service's monotonic one
        let since = now.timeIntervalSince(lastRestoreFollow ?? record.finishedAt)
        guard since >= Self.restoreFollowSeconds || since < 0 else { return }   // negative: the clock was set back
        lastRestoreFollow = now
        guard controller.followCheckRestore(readLimit: readLimit) else { return }
        setup.restoreFollowed(.macOSChargeLimit, detail: "macOS took the limit back late")
        log("macOS took back the limit a setup check had changed")
        lastRestoreFollow = nil
    }

    /// The watch of the limit's trial, while there is one.
    private func currentTrialWatch(_ controller: SMCController) -> LimitTrialWatch? {
        let name = SetupFeature.macOSChargeLimit.rawValue
        guard setup != nil, controller.policy.macOSChargeLimit, let trial = controller.policy.trial[name],
              controller.policy.verifiedOn[name] != trial.stamp else { trialWatch = nil; return nil }
        if trialWatch == nil { trialWatch = LimitTrialWatch(needsChange: !trial.passedBefore) }
        return trialWatch
    }

    /// Once a minute while macOS's limit is on trial: does macOS report and keep the limit it was given?
    /// Not while a check runs (it answers the question itself) or while the charger is switched off.
    private func watchLimitTrial(_ controller: SMCController, now: Date) {
        guard let setup, setup.running == nil, let watch = currentTrialWatch(controller) else { lastTrialLook = nil; return }
        if let last = lastTrialLook, (0..<LimitTrialWatch.lookSeconds).contains(now.timeIntervalSince(last)) { return }
        lastTrialLook = now
        guard controller.current.adapterEnabled, let battery = readBattery(), battery.isPluggedIn else { watch.cannotSee(); return }
        let verdict = watch.look(.init(limitOn: controller.macOSLimitPrefs?.limitOn, reported: readLimit(), percent: battery.percent,
                                       amperageMA: battery.amperageMA, inputW: inputPower, at: now))
        switch verdict {
        case .watching: return
        case .kept(let evidence):
            setup.endTrial(evidence: evidence + " " + ISO8601DateFormatter().string(from: setup.now), lines: watch.lines)
            log("macOS charge limit confirmed in use: \(evidence)")
        case .notKept(let why):
            setup.endTrial(evidence: nil, lines: watch.lines + [why])
            log("macOS charge limit switched off until its check passes: \(why)")
        }
        syncPolicy()
    }

    /// Reloads the controller's policy and record if the setup runner changed the policy or a check
    /// ended since the last look. A feature whose check failed is kept off even when its switch-off
    /// couldn't be saved yet (a full disk); the save is tried again here first.
    private func syncPolicy() {
        guard let setup, let controller else { return }
        setup.saveWhatWasntSaved()
        let generation = setup.policyGeneration
        guard generation != policySeen else { return }
        policySeen = generation
        controller.reloadPolicy(keepingOff: Set(setup.heldOff.map(\.rawValue)))
        controller.refreshFromRecord()
    }

    /// Undoes one feature's change before it is switched off, as `--reset` would for that mechanism.
    /// True when nothing of it is left changed.
    private func undoForSwitchOff(_ f: SetupFeature, _ controller: SMCController) -> Bool {
        func apply(_ change: (inout AppliedState) -> Void) -> Bool {
            var s = controller.current
            change(&s)
            do {
                try controller.apply(s)
                change(&requested)
                if controller.current == .safeDefault { holder = nil }
                return true
            } catch {
                log("switch off \(f.rawValue): undo failed: \(error)")
                return false
            }
        }
        let listed = Set(controller.outstandingChanges)
        switch f {
        case .adapterControl:
            guard !controller.current.adapterEnabled || listed.contains(Mechanism.adapter.rawValue) else { return true }
            return apply { $0.adapterEnabled = true } && !controller.outstandingChanges.contains(Mechanism.adapter.rawValue)
        case .macOSChargeLimit:
            guard controller.macOSLimitChanged else { return true }
            return controller.restoreMacOSLimit() != .failed
        case .powerMetrics, .powerMode:
            return true
        }
    }

    static let powerMetricsDisabled = "Power sampling (powermetrics) is disabled in the write policy"

    static func resetIncomplete(_ still: [String]) -> String {
        "Reset incomplete: still recorded as changed: \(still.joined(separator: ", ")). The helper keeps retrying; sudo com.plateau.helper --reset also retries."
    }

    // MARK: Energy Mode (High Power and Low Power), in two halves

    /// `pmset` can take a while or hang, and the daemon's safeguards (watchdog, battery floor, sleep,
    /// SIGTERM rollback) share one queue. So `handle` checks the request on that queue with
    /// `energyModeGate`, runs `pmset` off it with a time limit, and builds the reply on it with
    /// `energyModeReply`.

    enum EnergyModeGate: Equatable { case refuse(String), run(EnergyMode, PowerSourceScope) }
    static let energyModeDisabled = "Energy Mode changes are disabled in the write policy"

    func energyModeGate(_ req: HelperRequest, uid: UInt32?, now: Date) -> EnergyModeGate {
        if holder != nil, now.timeIntervalSince(lastContact) > HelperIPC.heartbeatTimeout { heartbeatLost() }
        return energyModeGate(req, isOtherUser: holder != nil && holder != uid)
    }

    private func energyModeGate(_ req: HelperRequest, isOtherUser: Bool) -> EnergyModeGate {
        syncPolicy()
        guard let controller else { return .refuse("SMC unavailable") }
        if setup?.running != nil { return .refuse(SetupCheckRunner.checkRunning) }
        guard controller.policy.powerMode else { return .refuse(Self.energyModeDisabled) }
        if isOtherUser { return .refuse(Self.otherUserInControl) }
        guard let mode = req.energyMode else { return .refuse("Missing value") }
        // One named source only: never every source at once (no `-a`).
        guard let scope = req.energyModeSource else { return .refuse("Missing power source") }
        return .run(mode, scope)
    }

    /// The reply to an Energy Mode run; each change made is logged (a root change of a system setting).
    func energyModeReply(_ mode: EnergyMode, _ scope: PowerSourceScope, _ outcome: Result<Int32, Error>) -> HelperResponse {
        switch outcome {
        case .success(0): logChange("Energy Mode set to \(mode.title) for the \(scope.rawValue)")
        case .success(let status): log("setting Energy Mode to \(mode.title) for the \(scope.rawValue): pmset exited \(status)")
        case .failure(let e): log("setting Energy Mode to \(mode.title) for the \(scope.rawValue) failed: \(e)")
        }
        return pmsetReply(outcome)
    }

    /// The reply to a `pmset powermode` run.
    func pmsetReply(_ outcome: Result<Int32, Error>) -> HelperResponse {
        func reply(ok: Bool = true, error: String? = nil) -> HelperResponse {
            HelperResponse(ok: ok, error: error, probe: controller?.probe, applied: controller?.current,
                           policy: controller?.policy, policyNote: controller?.policyNote,
                           macOSLimitChanged: controller?.macOSLimitChanged)
        }
        switch outcome {
        case .success(0): return reply()
        case .success(let status): return reply(ok: false, error: "pmset exited \(status)")
        case .failure(let e): return reply(ok: false, error: "\(e)")
        }
    }

    // MARK: Watchdog (every 15 s in the daemon)

    enum WatchdogAction: Equatable { case none, floor, heartbeatLost }

    @discardableResult
    func watchdogTick(now: Date) -> [WatchdogAction] {
        guard let controller else { return [] }
        // A check that ended since the last request ran with its own controller: see what it left.
        syncPolicy()
        var acted: [WatchdogAction] = []
        // The app went quiet during a check: stop it (it restores first). Not waited for here, so the
        // service keeps answering; the rollback below only repeats the check's own restore.
        if let setup, setup.running != nil, now.timeIntervalSince(lastContact) > HelperIPC.heartbeatTimeout {
            setup.stop(why: "Plateau stopped answering")
        }
        followCheckRestore(controller)
        watchLimitTrial(controller, now: now)
        controller.settleMacOSLimitRecord()
        if controller.enforceFloor(now: now) {
            log("battery reached the floor: adapter re-enabled")
            acted.append(.floor)
        }
        if now.timeIntervalSince(lastContact) > HelperIPC.heartbeatTimeout, heartbeatLost() {
            acted.append(.heartbeatLost)
        }
        return acted
    }

    /// The app in control went quiet: back to the defaults (the charger on). Returns true if that
    /// changed anything.
    @discardableResult
    private func heartbeatLost() -> Bool {
        holder = nil
        guard let controller, controller.current != .safeDefault else { return false }
        requested = .safeDefault
        restore(why: "app heartbeat lost")
        return true
    }

    // MARK: Sleep and shutdown

    static let goingToSleep = "disable adapter (the Mac is going to sleep)"
    /// Set when macOS says it will sleep, cleared when it says it has powered on again. While
    /// set, no request can switch the charger off: an `apply` queued behind the sleep notification would
    /// otherwise undo what `willSleep` just did, with nothing awake to supervise it.
    private(set) var sleepingSince: Date?
    /// The latch lets go by itself after this long, in case the powered-on message never comes. The
    /// daemon's clock keeps counting while the Mac sleeps, so after a longer sleep it has gone at wake.
    static let sleepLatchTimeout: TimeInterval = 300

    /// Whether the Mac is between "will sleep" and "has powered on" (and the latch hasn't timed out).
    func sleepLatched(now: Date) -> Bool {
        guard let since = sleepingSince else { return false }
        guard now.timeIntervalSince(since) < Self.sleepLatchTimeout else {
            sleepingSince = nil
            log("no powered-on message within \(Int(Self.sleepLatchTimeout)) s of sleep: switching the charger off is allowed again")
            return false
        }
        return true
    }

    /// kIOMessageSystemWillSleep: sleep that is going ahead. Latches, then switches the charger on.
    @discardableResult
    func systemWillSleep(now: Date) -> Bool {
        sleepingSince = now
        return willSleep()
    }

    /// kIOMessageSystemHasPoweredOn: awake again; the app's next request may switch the charger off.
    func systemHasPoweredOn() {
        sleepingSince = nil
    }

    /// Before system sleep: nothing can supervise a discharge while the Mac is asleep. Retried for about
    /// 2 s; returns whether the charger is confirmed on (the daemon lets the Mac sleep either way).
    @discardableResult
    func willSleep() -> Bool {
        stopSetupCheck(why: "the Mac went to sleep", waitingUpTo: Self.checkStopWaitOnSleep)
        syncPolicy()   // what the stopped check left on record
        guard let controller else { return true }
        let wasOff = !controller.current.adapterEnabled
        for attempt in 1...Self.sleepRetries {
            if controller.prepareForSleep() {
                if wasOff { log("before sleep: charger switched back on") }
                return true
            }
            if attempt < Self.sleepRetries { pause(Self.sleepRetryDelay) }
        }
        log("ERROR: the charger could not be confirmed on before sleep (\(Self.sleepRetries) tries)")
        return false
    }

    /// SIGTERM/SIGINT/SIGHUP (launchd stop, uninstall): restore every default before exiting, retried
    /// for about 5 s. Returns whether charging is back to the Mac's defaults (the daemon's exit status).
    @discardableResult
    func terminate(why: String) -> Bool {
        stopSetupCheck(why: why, waitingUpTo: Self.checkStopWaitOnTerminate)
        syncPolicy()   // what the stopped check left on record
        requested = .safeDefault
        holder = nil
        guard let controller else { return true }
        for attempt in 1...Self.terminateRetries {
            restore(why: attempt == 1 ? why : "\(why), try \(attempt)")
            if controller.chargingAtDefaults { return true }
            if attempt < Self.terminateRetries { pause(Self.terminateRetryDelay) }
        }
        log("ERROR: still recorded as changed after \(Self.terminateRetries) tries: \(controller.outstandingChanges.joined(separator: ", ")). Run: sudo \(HelperIPC.installedBinary) --reset")
        return false
    }
}
