import Foundation

/// The words of one "Setting up on this Mac" row (docs/superpowers/specs/2026-12-22-one-password-setup-design.md).
enum SetupRow {
    /// The names the rest of the app uses for what each check covers.
    static func title(_ f: SetupFeature) -> String {
        switch f {
        case .powerMetrics: return "Power by component"
        case .powerMode: return "Energy Mode"
        case .adapterControl: return "Charger switch"
        case .macOSChargeLimit: return "macOS's Charge Limit"
        }
    }

    /// What a pass switches on, in the names its features have elsewhere (`SetupFeature.turnsOn`).
    /// `noHighPower`: this Mac has only Low Power Mode (`AppModel.hasNoHighPower`).
    static func unlocks(_ f: SetupFeature, noHighPower: Bool = false) -> String {
        switch f {
        case .adapterControl: return "Discharge, Calibration and Heat protection"
        case .macOSChargeLimit: return "changing the limit from Plateau, Top up, Pause charging and Heat protection"
        case .powerMode: return noHighPower ? "Low Power Mode" : "Low Power Mode and High Power Mode"
        case .powerMetrics: return "CPU, GPU and Neural Engine power on Overview"
        }
    }

    static func turnsOn(_ f: SetupFeature, noHighPower: Bool = false) -> String { "Turns on: " + unlocks(f, noHighPower: noHighPower) }

    /// What **Switch off** undoes, on its tooltip: your limit goes with it.
    static func switchOffHelp(_ f: SetupFeature) -> String {
        switch f {
        case .macOSChargeLimit: return "Switches these off and puts macOS's Charge Limit back to what it was before Plateau changed it"
        case .adapterControl: return "Switches these off and puts the charger back on"
        case .powerMode: return "Switches these off. Energy Mode stays as it is now"
        case .powerMetrics: return "Switches this off"
        }
    }

    /// A row's words before the helper is there: the checks are the helper's.
    static let beforeHelper = "Runs once the helper is installed"
    static let checkNowHelp = "Runs the full check now. It usually takes \(usualTime(.macOSChargeLimit)), and your limit goes up by \(SetupScheduler.raiseBy) points until it ends."
    static let limitBeforeHelper = "Works once the helper is installed"

    /// The limit check's row while macOS's Charge Limit is off: the check needs a limit to raise, and the
    /// form that sets one where there's none isn't approved (`SetupFeature.noLimitFormApproved`).
    static let chargeLimitOffWaiting = "Waiting: Charge Limit is off. Turn it on in System Settings → Battery → Charging, at 90% or lower"

    /// How long a check usually takes (README, "What each check does").
    static func usualTime(_ f: SetupFeature) -> String {
        switch f {
        case .powerMetrics, .powerMode: return "a few seconds"
        case .adapterControl: return "up to 5 minutes"
        case .macOSChargeLimit: return "6 to 8 minutes"
        }
    }

    /// How far a running check is, for its row and the banner: the usual time, and the minutes so far.
    static func progress(_ f: SetupFeature, startedAt: Date, now: Date) -> String {
        let usualMost: Int
        switch f {
        case .powerMetrics, .powerMode: return "Usually takes \(usualTime(f))"
        case .adapterControl: usualMost = 5
        case .macOSChargeLimit: usualMost = 8
        }
        let done = max(0, Int(now.timeIntervalSince(startedAt) / 60))
        if done > usualMost {
            return "Taking longer than usual: \(done) minutes so far" + (f == .macOSChargeLimit ? ", at most about 30" : "")
        }
        return "Usually takes \(usualTime(f))" + (done > 0 ? ", \(done) so far" : "")
    }

    /// "22 Dec", in this Mac's time zone.
    static func shortDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.setLocalizedDateFormatFromTemplate("d MMM")
        return f.string(from: d)
    }

    /// The row's state in words. `waiting` is the scheduler's (`SetupScheduler.waiting`), shown for a
    /// check that hasn't run, or will run again; `on` is whether the helper's policy has the feature on;
    /// `trial` is the limit's while it's on before its check has passed, and `checkNow` when its button can run.
    static func words(_ s: SetupFeatureState, running: RunningCheck?, waiting: String?, now: Date,
                      stamp: String = MachineIdentity.current.stamp, on: Bool = true,
                      trial: WritePolicy.Trial? = nil, overdue: Bool = false, checkNow: String? = nil) -> String {
        let f = s.feature
        if let running, running.feature == f {
            return "Checking… " + progress(f, startedAt: running.startedAt, now: now)
        }
        guard s.consented else { return "Off: update the helper above to check this" }
        if let trial, s.record?.result != .restoring {
            let state = overdue ? "On. Plateau will run its check by itself"
                : trial.passedBefore ? "On. macOS was updated, so Plateau confirms it in the background" : "On. Plateau confirms it in the background as you use it"
            return state + (checkNow.map { ". " + $0 } ?? "")
        }
        guard let r = s.record else { return waiting ?? "Not checked yet" }
        if r.switchedOffByYou { return "Off: you switched it off" }
        switch r.result {
        case .passed:
            if r.stillCounts(stamp: stamp) {
                return on ? "On, checked \(shortDate(r.finishedAt))" : "Off: check it again to switch it on"
            }
            // It runs again by itself: say what it waits for, as a refused or stopped row does.
            return waiting ?? (r.stamp != stamp ? "macOS was updated: checking again" : "Plateau's check changed: checking again")
        case .failed:
            return "Didn't pass: \(r.detail ?? "no reason was given")"
        case .refused:
            return waiting ?? "Not checked yet: \(r.detail ?? "it couldn't start")"
        case .stopped:
            if r.detail == CheckRecord.stoppedByYou { return "Stopped: you stopped it" }
            return waiting ?? "Stopped: \(r.detail ?? "it didn't finish"), so it runs again later"
        case .restoring:
            return "Putting your limit back"
        }
    }
}

extension AppModel {
    /// What `f`'s check is waiting for, in words for its row; nil when its conditions are met now.
    /// With the charger held off this Mac can read "unplugged": the charger is still there.
    func setupWaiting(for f: SetupFeature) -> String? {
        // Nothing to raise and put back: the person's step comes first, whatever the battery is doing.
        if f == .macOSChargeLimit, macOSLimitOff, !SetupFeature.noLimitFormApproved { return SetupRow.chargeLimitOffWaiting }
        return setupWait(for: f)?.words
    }

    /// The same as a value, for the notice after a macOS update.
    func setupWait(for f: SetupFeature) -> SetupScheduler.Wait? {
        let (battery, limit) = setupCheckInputs
        return SetupScheduler.wait(for: f, battery: battery, macOSLimit: limit)
    }

    /// The battery and macOS's limit as the checks' conditions read them.
    var setupCheckInputs: (battery: BatterySnapshot?, limit: SystemChargeLimit?) {
        var battery = snapshot
        battery?.isPluggedIn = effectivelyPluggedIn
        // The renderer's preview pretends macOS's limit; nothing real is read there.
        let limit = previewProbe == nil ? systemLimit
            : previewMacOSLimit.map { SystemChargeLimit(.limits([.init(soc: $0, reason: "manualChargeLimit", terminated: false)])) }
                ?? SystemChargeLimit(.none)
        return (battery, limit)
    }
}

/// The banner's first line while a check runs.
enum SetupBanner {
    static func text(_ f: SetupFeature) -> String {
        let t = SetupRow.title(f)
        // Lower-case the first letter, except for a name ("Energy Mode", "macOS's").
        let lowered = f == .adapterControl || f == .powerMetrics ? t.prefix(1).lowercased() + t.dropFirst() : t
        return "Checking \(lowered) on this Mac"
    }
}

/// The notifications a new status brings.
enum SetupNotices {
    static func passed(_ f: SetupFeature, noHighPower: Bool = false) -> String {
        "\(SetupRow.title(f)) passed its check on this Mac. On now: \(SetupRow.unlocks(f, noHighPower: noHighPower))."
    }
    static func failed(_ f: SetupFeature) -> String { "\(SetupRow.title(f)) didn't pass its check on this Mac: see Hardware & Safety" }

    static let limitNotKept = "macOS didn't keep the limit Plateau set. Set Charge Limit in System Settings → Battery for now; open Plateau to see what it does next."

    /// A pass or a failure that wasn't in `old`. The first status (nil `old`) only sets the baseline.
    static func news(from old: SetupStatus?, to new: SetupStatus, noHighPower: Bool = false) -> [PlateauNotification] {
        guard let old else { return [] }
        return new.features.compactMap { s -> PlateauNotification? in
            guard let r = s.record, !r.switchedOffByYou else { return nil }
            let before = old.state(s.feature)?.record
            guard before?.finishedAt != r.finishedAt || before?.result != r.result else { return nil }
            let body: String
            switch r.result {
            // Confirmed in use, it was on already: nothing changed for the person.
            case .passed: if r.detail == CheckRecord.confirmedInUse { return nil }; body = passed(s.feature, noHighPower: noHighPower)
            case .failed: body = failed(s.feature)
            case .refused where r.detail == CheckRecord.limitNotKept: body = limitNotKept
            default: return nil
            }
            return PlateauNotification(kind: .featureChecks, title: "Plateau", body: body)
        }
    }
}

extension WritePolicy {
    func allows(_ f: SetupFeature) -> Bool {
        switch f {
        case .powerMetrics: return powerMetrics
        case .powerMode: return powerMode
        case .adapterControl: return adapterControl
        case .macOSChargeLimit: return macOSChargeLimit
        }
    }
}
