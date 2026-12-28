import Foundation

/// The notice at the top of the popover and the dashboard after a macOS update: the features whose checks
/// passed on the build before stay off until they pass on this one (docs/SAFETY.md §2a), and this says so,
/// with the person's step where there is one.
struct MacOSUpdateNotice: Equatable {
    var title: String
    var message: String
    /// macOS's limit is off, or too high for the check to raise: the person sets it, in Battery Settings.
    var needsChargeLimit = false

    static let stepTitle = "macOS was updated: one step needed"
    static let waitingTitle = "macOS was updated: waiting to check"
    static let checkingTitle = "macOS was updated: checking now"

    /// What `pending` switches back on, inside a sentence.
    private static func names(_ pending: [SetupFeature]) -> String {
        guard pending.count == 1 else { return "the features that are off" }
        switch pending[0] {
        case .macOSChargeLimit: return "your limit, Top up and Pause charging"
        case .adapterControl: return "Discharge, Calibration and Heat protection"
        case .powerMode: return "Low Power Mode and High Power Mode"
        case .powerMetrics: return "power by component"
        }
    }

    /// What's off meanwhile, as the end of a sentence.
    private static func off(_ pending: [SetupFeature]) -> String {
        guard pending.count == 1 else { return "some features are off." }
        switch pending[0] {
        case .macOSChargeLimit: return "you can't set the limit from Plateau, and Top up and Pause charging are off."
        case .powerMetrics: return "power by component is off."
        case .adapterControl, .powerMode: return names(pending) + " are off."
        }
    }

    /// `wait`: what each pending check waits for, nil for one that can run now.
    static func of(pending: [SetupFeature], running: Bool, wait: (SetupFeature) -> SetupScheduler.Wait?) -> MacOSUpdateNotice? {
        guard !pending.isEmpty else { return nil }
        if running { return MacOSUpdateNotice(title: checkingTitle, message: "Until it's done, \(off(pending))") }
        // The person's steps come before anything Plateau does by itself.
        if pending.contains(.macOSChargeLimit) {
            switch wait(.macOSChargeLimit) {
            case .noLimitSet?, .limitAbove?:
                return MacOSUpdateNotice(title: stepTitle, message: "In Battery Settings, click the info button next to Charging and set Charge Limit to \(100 - SetupScheduler.raiseBy)% or lower. Keep the charger connected. Plateau then checks it and switches \(names(pending)) back on.", needsChargeLimit: true)
            default: break
            }
        }
        let waits = pending.map(wait)
        let byItself = MacOSUpdateNotice(title: waitingTitle, message: "Plateau checks by itself, so there's nothing you need to do. Until it has, \(off(pending))")
        if waits.contains(nil) { return byItself }
        if waits.contains(.charger) {
            return MacOSUpdateNotice(title: stepTitle, message: "Plug in the charger. Plateau then checks by itself and switches \(names(pending)) back on.")
        }
        let until: String
        switch waits[0] {
        case .batteryBetween(let range)?: until = "the battery is between \(range.lowerBound)% and \(range.upperBound)%"
        case .batteryAtLeast(let percent)?: until = "the battery is at \(percent)% or more"
        case .batteryChargingAtLeast(let percent)?: until = "the battery is charging at \(percent)% or more"
        case .chargingToStop?: until = "the battery stops charging"
        case .batteryReading?, .limitReading?, .charger?, .noLimitSet?, .limitAbove?, nil: return byItself
        }
        return MacOSUpdateNotice(title: waitingTitle, message: "Plateau checks by itself once \(until). Until then, \(off(pending))")
    }
}

extension AppModel {
    /// The checks that passed on another macOS build of this Mac and haven't passed on this one. A check
    /// refused or cut short since then replaced that pass in its record; the policy still names the build it passed on.
    /// Not one that failed or that the person switched off or stopped: those aren't waiting for the update.
    var checksPendingAfterMacOSUpdate: [SetupFeature] {
        guard realCapabilities, helperShownConnected, let setup else { return [] }
        return SetupFeature.allCases.filter { f in
            guard let s = setup.state(f), s.consented, let r = s.record,
                  SetupScheduler.needsCheck(r, stamp: Self.machineStamp) else { return false }
            let passedOn = r.result == .passed ? r.stamp : policy.verifiedOn[f.rawValue]
            return passedOn.map { Self.isOtherBuild($0, of: Self.machineStamp) } ?? false
        }
    }

    /// Whether `stamp` is the same Mac model on another macOS build ("Mac16,7 macOS 26C62"). Another
    /// model means the settings came from another Mac, which isn't an update.
    static func isOtherBuild(_ stamp: String, of current: String) -> Bool {
        let a = stamp.components(separatedBy: " macOS "), b = current.components(separatedBy: " macOS ")
        return a.count == 2 && b.count == 2 && a[0] == b[0] && a[1] != b[1]
    }

    /// The notice has the Charge Limit step and its button, so the screens don't ask for it again under it.
    var updateNoticeAsksForChargeLimit: Bool { macOSUpdateNotice?.needsChargeLimit == true }

    var macOSUpdateNotice: MacOSUpdateNotice? {
        // A helper from another version that leaves nothing working has its own banner, with its button.
        if helperSetup == .differentCode, !canUse(.chargeLimit), !canUse(.discharge) { return nil }
        return MacOSUpdateNotice.of(pending: checksPendingAfterMacOSUpdate, running: setupCheckRunning != nil, wait: setupWait(for:))
    }
}
