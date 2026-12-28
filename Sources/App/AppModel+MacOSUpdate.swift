import Foundation

/// The notice at the top of the popover and the dashboard after a macOS update: the features whose checks
/// passed on the build before stay off until they pass on this one (docs/SAFETY.md §2a), and this says so,
/// with the person's step where there is one.
struct MacOSUpdateNotice: Equatable {
    /// One thing the check needs before it starts.
    struct Need: Equatable {
        var text: String
        var met: Bool
        /// What it is now ("now 88%"), where that helps.
        var now: String? = nil
    }

    var title: String
    /// The person's step, or that there's none.
    var message: String
    /// Everything the check needs to start; empty for checks that need nothing.
    var needs: [Need] = []
    /// When it starts, how long it takes, and what's off until then.
    var timing: String
    /// The banner's button, where the person has something to do in the app or in System Settings.
    enum Action: Equatable { case batterySettings, checkAgain(SetupFeature), checkNow(SetupFeature) }
    var action: Action? = nil
    /// macOS's limit is off, or too high for the check to raise: the person sets it, in Battery Settings.
    var needsChargeLimit: Bool { action == .batterySettings && !stepDone }
    var symbol = "gearshape.arrow.triangle.2.circlepath"
    /// The person's step in Battery Settings is done: its button stays, but no longer as the main one.
    var stepDone = false
    /// In the popover, said instead of the list and the timing.
    var popoverWords: String? = nil

    static let failedTitle = "macOS was updated: check didn't pass"
    static let restoringTitle = "macOS was updated: putting your limit back"
    static let setLimitTitle = "macOS was updated: set Charge Limit"
    static let plugInTitle = "macOS was updated: plug in the charger"
    static let waitingTitle = "macOS was updated: getting ready"

    /// What's off until the checks have passed.
    private static func off(_ pending: [SetupFeature]) -> String {
        guard pending.count == 1 else { return "Until the checks pass, some features are off." }
        switch pending[0] {
        case .macOSChargeLimit: return "Until it passes, Top up, Pause charging and setting the limit from Plateau are off."
        case .adapterControl: return "Until it passes, Discharge, Calibration and Heat protection are off."
        case .powerMode: return "Until it passes, Low Power Mode and High Power Mode are off."
        case .powerMetrics: return "Until it passes, power by component is off."
        }
    }

    private static func timing(_ pending: [SetupFeature], needs: [Need], cutShort: Bool) -> String {
        let time: String
        if pending.count == 1 { time = SetupRow.usualTime(pending[0]) }
        else if pending.contains(.macOSChargeLimit) { time = pending.contains(.adapterControl) ? "about 15 minutes in all" : "about 10 minutes in all" }
        else { time = pending.contains(.adapterControl) ? "about 5 minutes in all" : "about a minute in all" }
        let start: String
        // The helper starts a check once an hour at most.
        if cutShort { start = "The last try was cut short, so it starts again by itself about an hour after that one" }
        else if needs.contains(where: { !$0.met }) { start = "Starts by itself 2 to 3 minutes after everything is ready" }
        else { start = "Starts by itself within 2 to 3 minutes" }
        return "\(start), then usually takes \(time). \(off(pending))"
    }

    /// Everything the pending checks need, in the order a person would see to it. The limit check's needs
    /// cover the charger check's; the other two need nothing.
    static func needs(_ pending: [SetupFeature], battery: BatterySnapshot?, limit: SystemChargeLimit?, busy: Bool) -> [Need] {
        var out: [Need] = []
        let percent = battery.map { "now \($0.percent)%" }
        if pending.contains(.macOSChargeLimit) {
            let most = 100 - SetupScheduler.raiseBy
            let value = limit?.effectiveLimit, ok = value.map { $0 <= most } ?? false
            out.append(Need(text: "Charger connected", met: battery?.isPluggedIn == true, now: battery.map { $0.isPluggedIn ? "now connected" : "now unplugged" }))
            out.append(Need(text: "Charge Limit at \(most)% or lower", met: ok,
                            now: value.map { "now \($0)%" } ?? (limit?.reading == SystemChargeLimit.Reading.none ? "now off" : nil)))
            if ok, let value {
                let range = SetupScheduler.batteryRange(limit: value)
                out.append(Need(text: "Battery between \(range.lowerBound)% and \(range.upperBound)%",
                                met: battery.map { range.contains($0.percent) } ?? false, now: percent))
            } else {
                out.append(Need(text: "Battery close to that limit", met: false, now: percent))
            }
            out.append(Need(text: "Battery not charging", met: battery.map { $0.amperageMA < SetupScheduler.chargingMA } ?? false,
                            now: battery.map { $0.amperageMA < SetupScheduler.chargingMA ? "now not charging" : "now charging" }))
        } else if pending.contains(.adapterControl) {
            out.append(Need(text: "Charger connected", met: battery?.isPluggedIn == true, now: battery.map { $0.isPluggedIn ? "now connected" : "now unplugged" }))
            out.append(Need(text: "Battery at \(SetupScheduler.chargerCheckMinimumPercent)% or more",
                            met: battery.map { $0.percent >= SetupScheduler.chargerCheckMinimumPercent } ?? false, now: percent))
        }
        // Only while it's in the way: it's rarely the reason, and the list stays short.
        if busy { out.append(Need(text: "No discharge, Top up, pause or calibration running", met: false)) }
        return out
    }

    /// The check on the new build didn't pass: Plateau doesn't run it again by itself, so the notice stays, with
    /// the button that does, once what it needs is ready (the helper refuses it before).
    static func failed(_ f: SetupFeature, battery: BatterySnapshot?, limit: SystemChargeLimit?, busy: Bool) -> MacOSUpdateNotice {
        MacOSUpdateNotice(title: failedTitle, message: "Run it again once everything below is ready.",
                          needs: needs([f], battery: battery, limit: limit, busy: busy),
                          timing: "You can run it once an hour. It usually takes \(SetupRow.usualTime(f)). \(off([f]))", action: .checkAgain(f))
    }

    /// On trial, macOS didn't keep the limit (`CheckRecord.limitNotKept`): Plateau's control is off, and the
    /// person has macOS's own until the check, which runs by itself, has passed.
    static func notKept(battery: BatterySnapshot?, limit: SystemChargeLimit?, busy: Bool) -> MacOSUpdateNotice {
        let needs = needs([.macOSChargeLimit], battery: battery, limit: limit, busy: busy)
        let most = 100 - SetupScheduler.raiseBy
        let set = limit?.effectiveLimit.flatMap { $0 <= most ? $0 : nil }
        let step = set.map { "macOS now shows a limit of \($0)%. You can change it in Battery Settings." }
            ?? "Set Charge Limit to \(most)% or lower in Battery Settings."
        return MacOSUpdateNotice(title: "macOS didn't keep your limit", message: step + " Plateau will check by itself whether it can set it again.",
                                 needs: needs, timing: timing([.macOSChargeLimit], needs: needs, cutShort: false), action: .batterySettings,
                                 symbol: "exclamationmark.circle", stepDone: set != nil,
                                 popoverWords: "Until then, Top up, Pause charging and setting the limit from Plateau are off.")
    }

    /// On trial for its full time without an answer: still on, and the check runs by itself. On the dashboard only.
    static func overdue(battery: BatterySnapshot?, limit: SystemChargeLimit?, busy: Bool) -> MacOSUpdateNotice {
        let needs = needs([.macOSChargeLimit], battery: battery, limit: limit, busy: busy)
        let start = needs.allSatisfy(\.met) ? "Starts by itself within 2 to 3 minutes, or click Check now." : "Starts by itself once everything is ready."
        return MacOSUpdateNotice(title: "Your limit is on", message: "Plateau couldn't confirm it in everyday use, so it will run a short check.", needs: needs,
                                 timing: "\(start) It usually takes \(SetupRow.usualTime(.macOSChargeLimit)), and your limit goes up by \(SetupScheduler.raiseBy) points until it ends.",
                                 action: .checkNow(.macOSChargeLimit))
    }

    /// The limit check is over and macOS hasn't taken the person's limit back yet; the helper follows it.
    static let restoring = MacOSUpdateNotice(title: restoringTitle, message: "The check is over, but macOS hasn't switched back to your limit yet. While charging, it does that when the battery's percentage next changes.",
                                             timing: "Keep the charger connected.")

    static func of(pending: [SetupFeature], battery: BatterySnapshot?, limit: SystemChargeLimit?, busy: Bool, cutShort: Bool = false) -> MacOSUpdateNotice? {
        guard !pending.isEmpty else { return nil }
        let needs = needs(pending, battery: battery, limit: limit, busy: busy)
        let timing = timing(pending, needs: needs, cutShort: cutShort)
        let limitWait = pending.contains(.macOSChargeLimit) ? SetupScheduler.wait(for: .macOSChargeLimit, battery: battery, macOSLimit: limit) : nil
        // The person's steps: macOS's limit first, then the charger. The rest comes by itself.
        switch limitWait {
        case .noLimitSet?, .limitAbove?:
            return MacOSUpdateNotice(title: setLimitTitle, message: "In Battery Settings, click the info button next to Charging and set Charge Limit to \(100 - SetupScheduler.raiseBy)% or lower. Plateau then checks that it can still change it.",
                                     needs: needs, timing: timing, action: .batterySettings)
        default: break
        }
        if let battery, !battery.isPluggedIn, !needs.isEmpty {
            return MacOSUpdateNotice(title: plugInTitle, message: "Plateau then checks that its features still work on this version.", needs: needs, timing: timing)
        }
        let message: String
        if needs.isEmpty { message = "Plateau checks that its features still work on this version. There's nothing to do." }
        else if needs.allSatisfy(\.met) { message = "Everything is ready. Keep the charger connected." }
        else if case .batteryBetween(let range)? = limitWait, let percent = battery?.percent {
            message = "Nothing to do: keep the charger connected while " + (percent > range.upperBound
                ? "macOS brings the battery down to your limit." : "the battery charges up to your limit.")
        } else { message = "Keep the charger connected." }
        return MacOSUpdateNotice(title: waitingTitle, message: message, needs: needs, timing: timing)
    }
}

extension AppModel {
    /// The checks that passed on another macOS build of this Mac and haven't passed on this one. A check
    /// refused or cut short since then replaced that pass in its record; the policy still names the build it passed on.
    /// Not one that failed or that the person switched off or stopped: those aren't waiting for the update.
    var checksPendingAfterMacOSUpdate: [SetupFeature] {
        guard realCapabilities, helperShownConnected, let setup else { return [] }
        return SetupFeature.allCases.filter { f in
            // On trial it's on already, and has its own note.
            guard f != .macOSChargeLimit || limitTrial == nil, let s = setup.state(f), s.consented, let r = s.record,
                  SetupScheduler.needsCheck(r, stamp: Self.machineStamp) else { return false }
            let passedOn = r.result == .passed ? r.stamp : policy.verifiedOn[f.rawValue]
            return passedOn.map { MachineIdentity.isOtherBuild($0, of: Self.machineStamp) } ?? false
        }
    }

    /// The checks that passed on another build of this Mac and whose run on this one ended as `result`.
    private func checksAfterMacOSUpdate(ended result: CheckResultKind) -> [SetupFeature] {
        guard realCapabilities, helperShownConnected, let setup else { return [] }
        return SetupFeature.allCases.filter { f in
            guard let s = setup.state(f), s.consented, let r = s.record, r.result == result, !r.switchedOffByYou, r.stamp == Self.machineStamp,
                  let passedOn = policy.verifiedOn[f.rawValue] else { return false }
            return MachineIdentity.isOtherBuild(passedOn, of: Self.machineStamp)
        }
    }

    /// The notice has the Charge Limit step and its button, so the screens don't ask for it again under it.
    var updateNoticeAsksForChargeLimit: Bool { macOSUpdateNotice?.needsChargeLimit == true }

    var macOSUpdateNotice: MacOSUpdateNotice? {
        // A helper from another version that leaves nothing working has its own banner, with its button.
        if helperSetup == .differentCode, !canUse(.chargeLimit), !canUse(.discharge) { return nil }
        // The banner for a running check takes its place.
        if setupCheckRunning != nil { return nil }
        let (battery, limit) = setupCheckInputs
        if !checksAfterMacOSUpdate(ended: .restoring).isEmpty { return .restoring }
        if limitNotKept { return .notKept(battery: battery, limit: limit, busy: setupChecksHeldBack) }
        // What Plateau still does by itself comes before a check that waits for a click.
        let pending = checksPendingAfterMacOSUpdate
        let cutShort = pending.count == 1 && checksAfterMacOSUpdate(ended: .stopped) == pending
        return MacOSUpdateNotice.of(pending: pending, battery: battery, limit: limit, busy: setupChecksHeldBack, cutShort: cutShort)
            ?? checksAfterMacOSUpdate(ended: .failed).last.map { .failed($0, battery: battery, limit: limit, busy: setupChecksHeldBack) }
    }
}
