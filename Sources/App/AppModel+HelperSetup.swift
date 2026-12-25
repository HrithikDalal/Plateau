import Foundation

/// The helper as the Hardware & Safety page's Helper section sees it.
enum HelperSetupState: Equatable {
    /// The simulator, or a model with no admin runner: the section has nothing to offer.
    case unused
    case notInstalled
    /// Its launchd file is installed but it isn't answering (stopped by a refused removal, for example).
    case stopped
    case running
    /// Running, but this account isn't an administrator, so the helper doesn't answer it.
    case notAdmin
    /// Built from different helper code than this app carries (or speaking another protocol version).
    case differentCode

    static func from(unused: Bool, connection: HelperConnection, helperBuild: String?, ours: String,
                     filesInstalled: Bool) -> HelperSetupState {
        if unused { return .unused }
        switch connection {
        case .connected:
            if let helperBuild, helperBuild != ours { return .differentCode }
            return .running
        case .incompatible:
            return .differentCode
        case .error(HelperClient.adminsOnly):
            return .notAdmin
        case .notInstalled, .error:
            return filesInstalled ? .stopped : .notInstalled
        }
    }
}

/// One root action the Helper section can run, each through macOS's password prompt.
enum HelperAction: Equatable {
    case install, update, start
    /// `forget`: also remove the checks' results, the policy they wrote and the agreement to them
    /// (otherwise they're kept, so installing again switches the same features back on).
    case remove(acceptLeftovers: Bool, forget: Bool = false)
}

/// What the last helper action came to, in words, with the follow-ups it offers.
struct HelperActionResult: Equatable {
    let text: String
    let isProblem: Bool
    let offers: [HelperAction]
    let offersIssueLink: Bool
    /// Everything the script printed, for a failure: shown under "Details".
    var details: String? = nil
}

extension AppModel {
    var helperSetup: HelperSetupState {
        HelperSetupState.from(unused: launchMode != .normal || simulation || adminRunner == nil,
                              connection: helper, helperBuild: link.helperBuild, ours: BuildInfo.helperSource,
                              filesInstalled: helperFilesInstalled())
    }

    /// The helper as a screen shows it. The renderer's normal-mode preview has no helper: not installed,
    /// unless it pretends one (a setup status to show).
    func helperSetupShown(asNormal: Bool) -> HelperSetupState {
        if asNormal && helperSetup == .unused { return helperShownConnected ? .running : .notInstalled }
        return helperSetup
    }

    /// Why installing, updating or removing can't start now, or nil.
    var helperActionBlocker: String? { helperActionBlocker(for: .install) }

    /// Why `action` can't start now, or nil. Installing, updating and removing stop the helper for a
    /// moment, and its rollback switches the charger back on, which would end a discharge, Top up or
    /// calibration halfway. Starting a stopped helper only gives control back, so no task blocks it.
    func helperActionBlocker(for action: HelperAction) -> String? {
        if helperActionRunning != nil { return "Wait for the helper action that's running to finish." }
        if let why = adminRunner?.unavailableReason { return why }
        if action == .start { return nil }
        if controller.topUpActive { return "Stop the Top up first: changing the helper stops it." }
        if controller.calibration != nil { return "Stop the calibration first: changing the helper stops it." }
        if requested.mode == .discharging || controller.manualDischargeTarget != nil {
            return "Stop the discharge first: changing the helper stops it."
        }
        return pauseHelperBlocker
    }

    static func adminRequest(for action: HelperAction) -> AdminRequest {
        switch action {
        case .install:
            return AdminRequest(arguments: ["install", BuildInfo.helperSHA256],
                                prompt: "Plateau wants to install its helper. It will check each feature on this Mac and switch on the ones that pass.")
        case .update:
            return AdminRequest(arguments: ["install", BuildInfo.helperSHA256],
                                prompt: "Plateau wants to update its helper to the version this app carries. It will check each feature on this Mac and switch on the ones that pass.")
        case .start:
            return AdminRequest(arguments: ["start"], prompt: "Plateau wants to start its helper again.")
        case .remove(let leftovers, let forget):
            var arguments = ["remove"]
            if leftovers { arguments.append("--accept-leftovers") }
            if forget { arguments.append("--forget") }
            let what = forget ? "remove its helper and forget which features passed their checks" : "remove its helper"
            return AdminRequest(arguments: arguments,
                                prompt: leftovers ? "Plateau wants to \(what) and leave macOS's Charge Limit as it is now."
                                                  : "Plateau wants to \(what). It first undoes its changes to the charger and macOS's Charge Limit.")
        }
    }

    /// Runs `action` through macOS's password prompt, unless something blocks it.
    func performHelperAction(_ action: HelperAction) {
        guard helperSetup != .unused, helperActionBlocker(for: action) == nil, let runner = adminRunner else { return }
        helperActionRunning = action
        helperActionResult = nil
        runner.run(Self.adminRequest(for: action)) { [weak self] outcome in
            self?.finishHelperAction(action, outcome)
        }
    }

    private func finishHelperAction(_ action: HelperAction, _ outcome: AdminOutcome) {
        helperActionRunning = nil
        // Up to a minute after the password: VoiceOver is told, whatever it's on by then.
        defer { if let result = helperActionResult { announce(result.text) } }
        if outcome == .cancelled {
            helperActionResult = HelperActionResult(text: "Cancelled: nothing was changed.", isProblem: false,
                                                    offers: [], offersIssueLink: false)
            return
        }
        refreshHelper(force: true)
        // A helper removed on purpose isn't "lost contact" a minute later.
        if action.isRemove, isSuccess(outcome) { forgetHelperContact() }
        helperActionResult = Self.result(of: action, outcome, stoppedNow: helperSetup == .stopped)
    }

    private func isSuccess(_ outcome: AdminOutcome) -> Bool {
        if case .finished(status: 0, _) = outcome { return true }
        return false
    }

    /// While the helper is being installed, updated, started or removed, nothing new starts that the
    /// helper's restart would end halfway: a discharge, Top up or calibration, by hand or on a schedule.
    var helperBusy: (full: String, short: String)? {
        if helperActionRunning != nil { return ("Plateau's helper is being changed; wait for that to finish", "Helper busy") }
        if setupCheckInProgress(now: currentDate()) { return ("Plateau is checking a feature on this Mac; wait for that to finish", "Checking") }
        return nil
    }

    static func result(of action: HelperAction, _ outcome: AdminOutcome, stoppedNow: Bool) -> HelperActionResult {
        let detail: String
        switch outcome {
        case .cancelled:
            return HelperActionResult(text: "Cancelled: nothing was changed.", isProblem: false, offers: [], offersIssueLink: false)
        case .finished(status: 0, _):
            let text: String
            switch action {
            case .install: text = "Helper installed and running. Plateau now checks each feature on this Mac and switches on the ones that pass."
            case .update: text = "Helper updated and running."
            case .start: text = "Helper running again."
            case .remove(let leftovers, let forget):
                text = (forget ? "Helper removed and its checks forgotten. " : "Helper removed. ")
                    + (leftovers ? "macOS's Charge Limit may still be as Plateau set it: check it in System Settings → Battery → Charging."
                                 : "Plateau's changes to the charger and macOS's Charge Limit were undone first.")
            }
            return HelperActionResult(text: text, isProblem: false, offers: [], offersIssueLink: false)
        case .finished(status: 3, let output) where action == .remove(acceptLeftovers: false, forget: action.forgets):
            return HelperActionResult(
                text: "The helper wasn't removed: macOS's Charge Limit couldn't be put back. Check System Settings → Battery → Charging.",
                isProblem: true, offers: [.remove(acceptLeftovers: true, forget: action.forgets), .start], offersIssueLink: false, details: output)
        case .finished(status: 4, let output) where action.isRemove:
            return HelperActionResult(
                text: "The helper wasn't removed: the charger reads as switched off, and Plateau has no record of doing that. Your Mac may not be charging. Quit any other battery app, restart the Mac, then try again.",
                isProblem: true, offers: [.start], offersIssueLink: true, details: output)
        case .finished(status: 1, let output) where action.isRemove:
            return HelperActionResult(
                text: "The helper wasn't removed: Plateau couldn't confirm the charger is back to normal, so it kept the helper, which can still put it back. Start the helper again, then try once more.",
                isProblem: true, offers: stoppedNow ? [.start] : [], offersIssueLink: false, details: output)
        case .finished(_, let output):
            // The scripts print their cause, then advice; the whole output goes under "Details".
            let text: String
            switch action {
            case .install: text = "The helper wasn't installed. The details below say why."
            case .update: text = "The helper wasn't updated. The details below say why."
            case .start: text = "The helper didn't start. The details below say why."
            case .remove: text = "The helper wasn't removed. The details below say why."
            }
            return HelperActionResult(text: text, isProblem: true, offers: stoppedNow ? [.start] : [],
                                      offersIssueLink: false, details: output)
        case .couldNotRun(let why):
            detail = why
        }
        return HelperActionResult(text: "The helper action didn't finish: \(detail)", isProblem: true,
                                  offers: stoppedNow ? [.start] : [], offersIssueLink: false)
    }
}

extension HelperAction {
    var isRemove: Bool { if case .remove = self { return true } else { return false } }
    var forgets: Bool { if case .remove(_, true) = self { return true } else { return false } }
}
