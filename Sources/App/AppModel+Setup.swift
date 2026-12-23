import Foundation

/// The helper's setup checks, from the app's side (docs/superpowers/specs/2026-12-22-one-password-setup-design.md):
/// it reads their status with the status poll, asks for a check, a stop or a switch-off,
/// and holds back every change of its own while a check runs (the helper refuses them then).
extension AppModel {
    /// The feature whose check is running in the helper, if any.
    var setupCheckRunning: SetupFeature? { setup?.running?.feature }

    /// While a check runs the helper is polled this often: for its progress, and as the sign the app
    /// is still there (the helper stops a check after 90 s without one).
    static let setupPollWhileChecking: TimeInterval = 5
    /// No check runs longer than this (the limit check's longest is about 20 minutes); past it a
    /// "running" status the app can no longer refresh isn't taken as a reason to stay quiet.
    static let longestCheck: TimeInterval = 30 * 60

    /// True while a check the app knows of is running and recent enough to trust.
    func setupCheckInProgress(now: Date) -> Bool {
        guard let running = setup?.running else { return false }
        return now.timeIntervalSince(running.startedAt) < Self.longestCheck
    }

    /// Asks the helper for the setup status. A helper without setup checks leaves `setup` empty.
    func pollSetup() {
        lastSetupPoll = currentDate()
        sendSetup(HelperRequest(command: .checkStatus), reportRefusal: false)
    }

    /// This Mac's model and macOS build, as the helper stamps its results.
    static let machineStamp = MachineIdentity.current.stamp

    /// Asks for the next check the scheduler picks, while the helper is connected and nothing else of
    /// Plateau's is running. A refusal isn't announced: the person didn't ask for this check.
    func runSetupScheduler(now: Date) {
        guard launchMode == .normal, !simulation, let setup, case .connected = helper else { return }
        guard let f = setupScheduler.next(status: setup, battery: snapshot, macOSLimit: systemLimit, busy: setupChecksHeldBack,
                                          stamp: Self.machineStamp, now: now) else { return }
        sendSetup(HelperRequest(command: .runCheck, setupFeature: f), reportRefusal: false)
    }

    /// What keeps the app from asking for a check by itself. The charger off for any reason (automatic
    /// discharge, a heat pause) counts: the helper refuses a check then, and a refused check waits an
    /// hour. A discharge, Top up or calibration counts only where it can run: one whose feature is off (as
    /// after a macOS update, until its check passes again) is waiting for these checks, and holding them
    /// back for it left both waiting for good. It carries on by itself once its check has passed. The
    /// same goes for macOS's limit lifted for one (`macOSLimitLiftInUse`).
    private var setupChecksHeldBack: Bool {
        if helperBusy != nil || chargerHeldOff || macOSLimitLiftInUse { return true }
        if canUse(.discharge), controller.manualDischargeTarget != nil || !requested.adapterEnabled { return true }
        if controller.topUpActive, canUse(.topUp) { return true }
        // Its charge steps need macOS's limit lifted where macOS holds one.
        if controller.calibration != nil, canUse(.calibration), !limitHeldByMacOS || canSetMacOSLimit { return true }
        return false
    }

    func requestCheck(_ f: SetupFeature) {
        if macOSLimitLiftInUse { lastActionMessage = Self.checkWaitsForMacOSLimit; return }
        sendSetup(HelperRequest(command: .runCheck, setupFeature: f))
    }

    static let checkWaitsForMacOSLimit = "Plateau has changed macOS's Charge Limit for a while, for Top up, calibration or a pause. Checks run once it's put back."

    /// macOS's limit changed for a while where Plateau can put it back: for a Top up, calibration or pause
    /// that runs, or waiting to be put back. A check now would hold the put-back off (the helper changes nothing else
    /// while a check runs), and quitting during it would leave the limit there until the next launch.
    /// Not for a task that waits for a check itself: that check must still run.
    var macOSLimitLiftInUse: Bool {
        guard controller.macOSLimitLiftedFrom != nil, canSetMacOSLimit else { return false }
        let topUp = controller.topUpActive, calibration = controller.calibration != nil
        return (!topUp && !calibration) || (topUp && canUse(.topUp)) || (calibration && canUse(.calibration))
    }

    func stopCheck() { sendSetup(HelperRequest(command: .stopCheck)) }
    func switchOff(_ f: SetupFeature) { sendSetup(HelperRequest(command: .switchOff, setupFeature: f)) }

    /// A check that passed or failed since the last status: a notification, if they're on.
    private func postSetupNews(from old: SetupStatus?, to new: SetupStatus) {
        guard !simulation, notificationSettings.isOn(.featureChecks), let notifier else { return }
        for note in SetupNotices.news(from: old, to: new) { notifier.post(note) }
    }

    /// macOS's limit check changes that limit while it runs. Once it has run, read the limit again
    /// before a Top up or calibration lifts it, so the limit put back afterwards is the person's.
    private func noteMacOSLimitCheck(from old: SetupStatus?, to new: SetupStatus) {
        let f = SetupFeature.macOSChargeLimit
        let running = new.running?.feature == f
        guard running || old?.running?.feature == f || (old != nil && old?.state(f) != new.state(f)) else { return }
        macOSLimitCheckSeen = currentDate()
        if !running { lastSystemLimitRead = .distantPast }
    }

    private func sendSetup(_ request: HelperRequest, reportRefusal: Bool = true) {
        helperSend(request) { [weak self] result in
            guard let self, case .success(let reply) = result else { return }
            var resultsChanged = false
            if reply.ok || reply.setup != nil {
                if let new = reply.setup {
                    self.postSetupNews(from: self.setup, to: new)
                    resultsChanged = self.setup.map { $0.features != new.features } ?? false
                    self.noteMacOSLimitCheck(from: self.setup, to: new)
                }
                self.setup = reply.setup
            }
            if !reply.ok, reportRefusal, let why = reply.error { self.lastActionMessage = why }
            // A switch-off or a pass changes the policy: bring it in now. A status poll is how the app
            // learns that a check ended, so a poll with new results does too; otherwise the row beside
            // the "is on" notification could say "Off" until the next heartbeat. (That refresh polls the
            // status again, which then shows nothing new.)
            if request.command != .checkStatus || resultsChanged { self.refreshHelper(force: true) }
        }
    }
}
