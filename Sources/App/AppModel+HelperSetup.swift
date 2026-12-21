import Foundation

/// The helper as the Hardware & Safety page's Helper section sees it.
enum HelperSetupState: Equatable {
    /// The simulator, or a model with no admin runner: the section has nothing to offer.
    case unused
    case notInstalled
    /// Its launchd file is installed but it isn't answering (stopped by a refused removal, for example).
    case stopped
    case running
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
        case .notInstalled, .error:
            return filesInstalled ? .stopped : .notInstalled
        }
    }
}

/// One root action the Helper section can run, each through macOS's password prompt.
enum HelperAction: Equatable {
    case install, update, start
    case remove(acceptLeftovers: Bool)
}

/// What the last helper action came to, in words, with the follow-ups it offers.
struct HelperActionResult: Equatable {
    let text: String
    let isProblem: Bool
    let offers: [HelperAction]
    let offersIssueLink: Bool
}

extension AppModel {
    var helperSetup: HelperSetupState {
        HelperSetupState.from(unused: launchMode != .normal || simulation || adminRunner == nil,
                              connection: helper, helperBuild: link.helperBuild, ours: BuildInfo.helperSource,
                              filesInstalled: helperFilesInstalled())
    }

    /// Why a helper action can't start now, or nil. Installing, updating and removing stop the helper
    /// for a moment, and its rollback switches the charger back on, which would end a discharge, Top up
    /// or calibration halfway.
    var helperActionBlocker: String? {
        if helperActionRunning != nil { return "Wait for the helper action that's running to finish." }
        if let why = adminRunner?.unavailableReason { return why }
        if controller.topUpActive { return "Stop the Top up first: changing the helper stops it." }
        if controller.calibration != nil { return "Stop the calibration first: changing the helper stops it." }
        if requested.mode == .discharging || controller.manualDischargeTarget != nil {
            return "Stop the discharge first: changing the helper stops it."
        }
        return nil
    }

    static func adminRequest(for action: HelperAction) -> AdminRequest {
        switch action {
        case .install:
            return AdminRequest(arguments: ["install", BuildInfo.helperSHA256],
                                prompt: "Plateau wants to install its helper. It changes charging only for features you switch on.")
        case .update:
            return AdminRequest(arguments: ["install", BuildInfo.helperSHA256],
                                prompt: "Plateau wants to update its helper to the version this app carries.")
        case .start:
            return AdminRequest(arguments: ["start"], prompt: "Plateau wants to start its helper again.")
        case .remove(acceptLeftovers: false):
            return AdminRequest(arguments: ["remove"],
                                prompt: "Plateau wants to remove its helper. It undoes every hardware change first.")
        case .remove(acceptLeftovers: true):
            return AdminRequest(arguments: ["remove", "--accept-leftovers"],
                                prompt: "Plateau wants to remove its helper and leave macOS's Charge Limit or the MagSafe light as they are now.")
        }
    }

    /// Runs `action` through macOS's password prompt, unless something blocks it.
    func performHelperAction(_ action: HelperAction) {
        guard helperSetup != .unused, helperActionBlocker == nil, let runner = adminRunner else { return }
        helperActionRunning = action
        helperActionResult = nil
        runner.run(Self.adminRequest(for: action)) { [weak self] outcome in
            self?.finishHelperAction(action, outcome)
        }
    }

    private func finishHelperAction(_ action: HelperAction, _ outcome: AdminOutcome) {
        helperActionRunning = nil
        if outcome == .cancelled {
            helperActionResult = HelperActionResult(text: "Cancelled: nothing was changed.", isProblem: false,
                                                    offers: [], offersIssueLink: false)
            return
        }
        refreshHelper(force: true)
        helperActionResult = Self.result(of: action, outcome, stoppedNow: helperSetup == .stopped)
    }

    static func result(of action: HelperAction, _ outcome: AdminOutcome, stoppedNow: Bool) -> HelperActionResult {
        let detail: String
        switch outcome {
        case .cancelled:
            return HelperActionResult(text: "Cancelled: nothing was changed.", isProblem: false, offers: [], offersIssueLink: false)
        case .finished(status: 0, _):
            let text: String
            switch action {
            case .install: text = "Helper installed and running. Charge control stays off until you switch features on."
            case .update: text = "Helper updated and running."
            case .start: text = "Helper running again."
            case .remove: text = "Helper removed. Every hardware change was undone first."
            }
            return HelperActionResult(text: text, isProblem: false, offers: [], offersIssueLink: false)
        case .finished(status: 3, _) where action == .remove(acceptLeftovers: false):
            return HelperActionResult(
                text: "The helper wasn't removed: macOS's Charge Limit or the MagSafe light couldn't be put back. Check System Settings → Battery → Charging.",
                isProblem: true, offers: [.remove(acceptLeftovers: true), .start], offersIssueLink: false)
        case .finished(status: 4, _) where action.isRemove:
            return HelperActionResult(
                text: "The helper wasn't removed: the charger key reads \"off\" but Plateau recorded no change. Plateau won't override this.",
                isProblem: true, offers: [.start], offersIssueLink: true)
        case .finished(let status, let output):
            let last = output.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            detail = last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "the script ended with status \(status)."
        case .couldNotRun(let why):
            detail = why
        }
        return HelperActionResult(text: "The helper action didn't finish: \(detail)", isProblem: true,
                                  offers: stoppedNow ? [.start] : [], offersIssueLink: false)
    }
}

extension HelperAction {
    var isRemove: Bool { if case .remove = self { return true } else { return false } }
}
