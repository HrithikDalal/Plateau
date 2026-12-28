import Foundation

/// macOS's Charge Limit on trial (`WritePolicy.Trial`): after an install and after a macOS update it works
/// at once, and the helper confirms it as it's used. What the screens say meanwhile, in one quiet note.
struct LimitTrialNote: Equatable {
    var title: String
    var message: String
    /// When **Check now** can run, while it can't; nil once it can.
    var checkNowWaits: String? = nil
    /// Nothing to check while the limit is off: the note has no button then.
    var offersCheck = true
    var symbol = "checkmark.circle"
    /// After a macOS update, or once the full check is due, the popover says it too. After an install only
    /// the dashboard does: nothing changed that the person should know of.
    var inPopover: Bool

    static func of(_ trial: WritePolicy.Trial, overdue: Bool, limitOff: Bool, wait: SetupScheduler.Wait?) -> LimitTrialNote {
        if limitOff {
            return LimitTrialNote(title: "Charge limit is off", message: "Choose a limit in Plateau to turn it on.", offersCheck: false,
                                  symbol: "minus.circle", inPopover: trial.passedBefore)
        }
        if overdue {
            // The popover's; the dashboard has the list and the button (`MacOSUpdateNotice.overdue`).
            return LimitTrialNote(title: "Your limit is on", message: "Plateau will run a short check by itself when the battery is near your limit.", inPopover: true)
        }
        return LimitTrialNote(title: trial.passedBefore ? "macOS was updated" : "Your limit is ready",
                              message: trial.passedBefore ? "Your limit stays on while Plateau confirms it in the background."
                                  : "Plateau confirms it in the background as you use your Mac. There's nothing to do.",
                              checkNowWaits: wait?.checkNowWords, inPopover: trial.passedBefore)
    }
}

extension SetupScheduler.Wait {
    /// When **Check now** can run, for the note and the row beside a button that can't be clicked yet.
    var checkNowWords: String {
        let when: String
        switch self {
        case .batteryReading: when = "once Plateau has read the battery"
        case .limitReading: when = "once Plateau has read macOS's limit"
        case .charger: when = "once the charger is plugged in"
        case .chargingToStop: when = "once the battery stops charging"
        case .batteryAtLeast(let p): when = "when the battery is at \(p)% or more"
        case .batteryBetween(let r): when = "when the battery is between \(r.lowerBound)% and \(r.upperBound)%"
        case .noLimitSet: when = "once you choose a limit"
        case .batteryChargingAtLeast(let p): when = "when the battery is at \(p)% or more and charging"
        case .limitAbove(let p): when = "when your limit is \(p)% or lower"
        }
        return "Check now is available \(when)."
    }
}

extension AppModel {
    /// The limit's trial on this Mac and macOS build, while the helper has it on.
    var limitTrial: WritePolicy.Trial? {
        if previewProbe != nil { return previewLimitTrial }
        guard realCapabilities, helperShownConnected, policy.macOSChargeLimit,
              let t = policy.trial[SetupFeature.macOSChargeLimit.rawValue], t.stamp == Self.machineStamp else { return nil }
        return t
    }

    /// Ordinary use hasn't confirmed the limit in time: it stays on, and Plateau runs the check itself.
    var limitTrialOverdue: Bool { limitTrial?.isOverdue(at: currentDate()) == true }

    private var trialLimitOff: Bool { macOSLimitOff || limitSwitchedOff }

    var limitTrialNote: LimitTrialNote? {
        guard let t = limitTrial, setupCheckRunning == nil else { return nil }
        return .of(t, overdue: limitTrialOverdue, limitOff: trialLimitOff, wait: setupWait(for: .macOSChargeLimit))
    }

    /// The dashboard's notice once the trial is overdue, with what the check needs and **Check now**.
    var limitOverdueNotice: MacOSUpdateNotice? {
        guard limitTrialOverdue, setupCheckRunning == nil, !trialLimitOff else { return nil }
        let (battery, limit) = setupCheckInputs
        return .overdue(battery: battery, limit: limit, busy: setupChecksHeldBack)
    }

    /// macOS didn't keep the limit while it was on trial: Plateau switched its control off.
    var limitNotKept: Bool {
        guard realCapabilities, helperShownConnected, !canUse(.topUp), let r = setup?.state(.macOSChargeLimit)?.record else { return false }
        return r.result == .refused && r.detail == CheckRecord.limitNotKept && r.stamp == Self.machineStamp && !r.switchedOffByYou
    }
}
