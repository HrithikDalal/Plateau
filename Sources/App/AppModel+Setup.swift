import Foundation

/// The helper's setup checks, from the app's side (docs/superpowers/specs/2026-12-22-one-password-setup-design.md):
/// it reads their status with the status poll, asks for a check, a stop, a switch-off or the LED answer,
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
        let busy = helperBusy != nil || controller.manualDischargeTarget != nil || controller.topUpActive
            || controller.calibration != nil
        guard let f = setupScheduler.next(status: setup, battery: snapshot, macOSLimit: systemLimit, busy: busy,
                                          stamp: Self.machineStamp, now: now) else { return }
        sendSetup(HelperRequest(command: .runCheck, setupFeature: f), reportRefusal: false)
    }

    /// The LED sequence passed in the last 10 minutes and the person hasn't said what they saw.
    func awaitingLEDAnswer(now: Date) -> Bool {
        guard let r = setup?.state(.magsafeLED)?.record, r.result == .passed, !r.switchedOffByYou,
              r.stillCounts(stamp: Self.machineStamp), !policy.magsafeLED else { return false }
        let age = now.timeIntervalSince(r.finishedAt)
        return age >= 0 && age <= 600
    }

    func requestCheck(_ f: SetupFeature) { sendSetup(HelperRequest(command: .runCheck, setupFeature: f)) }

    /// The light sheet's Start: a refusal shows in the sheet, not behind it.
    func startLEDCheck() {
        ledStartedAt = currentDate()
        ledRefusal = nil
        sendSetup(HelperRequest(command: .runCheck, setupFeature: .magsafeLED), reportRefusal: false) { [weak self] why in
            self?.ledRefusal = why
        }
    }

    /// What the light sheet shows now.
    func ledSheetStep(now: Date) -> LEDSheet.Step {
        LEDSheet.step(setup?.state(.magsafeLED)?.record, running: setupCheckRunning == .magsafeLED,
                      awaiting: awaitingLEDAnswer(now: now), startedAt: ledStartedAt, refusal: ledRefusal,
                      stamp: Self.machineStamp)
    }
    func stopCheck() { sendSetup(HelperRequest(command: .stopCheck)) }
    func switchOff(_ f: SetupFeature) { sendSetup(HelperRequest(command: .switchOff, setupFeature: f)) }
    func answerLED(looked: Bool) { sendSetup(HelperRequest(command: .confirmLED, ledLooked: looked)) }

    /// A check that passed or failed since the last status: a notification, if they're on.
    private func postSetupNews(from old: SetupStatus?, to new: SetupStatus) {
        guard !simulation, notificationSettings.isOn(.featureChecks), let notifier else { return }
        for note in SetupNotices.news(from: old, to: new) { notifier.post(note) }
    }

    private func sendSetup(_ request: HelperRequest, reportRefusal: Bool = true,
                           onRefusal: (@MainActor (String) -> Void)? = nil) {
        helperSend(request) { [weak self] result in
            guard let self, case .success(let reply) = result else { return }
            if reply.ok || reply.setup != nil {
                if let new = reply.setup { self.postSetupNews(from: self.setup, to: new) }
                self.setup = reply.setup
            }
            if !reply.ok, reportRefusal, let why = reply.error { self.lastActionMessage = why }
            if !reply.ok, let why = reply.error { onRefusal?(why) }
            // A switch-off or a pass changes the policy: the next status poll brings it in.
            if request.command != .checkStatus { self.refreshHelper(force: true) }
        }
    }
}
