import Foundation

/// The words of one "Setting up on this Mac" row (docs/superpowers/specs/2026-12-22-one-password-setup-design.md).
enum SetupRow {
    static func title(_ f: SetupFeature) -> String {
        switch f {
        case .powerMetrics: return "Power readings"
        case .powerMode: return "Energy Mode"
        case .adapterControl: return "Charger control"
        case .macOSChargeLimit: return "macOS's charge limit"
        case .magsafeLED: return "MagSafe light"
        }
    }

    /// How long a check usually takes at most, in minutes; nil for checks that take seconds.
    static func expectedMinutes(_ f: SetupFeature) -> Int? {
        switch f {
        case .powerMetrics, .powerMode: return nil
        case .adapterControl: return 5
        case .macOSChargeLimit: return 15
        case .magsafeLED: return 1
        }
    }

    /// "22 Dec", in this Mac's time zone.
    static func shortDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.setLocalizedDateFormatFromTemplate("d MMM")
        return f.string(from: d)
    }

    /// The row's state in words. `waiting` is the scheduler's (`SetupScheduler.waiting`), shown for a
    /// check that hasn't run, or will run again; `awaitingAnswer` is the LED's passed sequence that
    /// the person hasn't answered yet; `on` is whether the helper's policy has the feature on.
    static func words(_ s: SetupFeatureState, running: RunningCheck?, waiting: String?, now: Date,
                      stamp: String = MachineIdentity.current.stamp, awaitingAnswer: Bool = false, on: Bool = true) -> String {
        let f = s.feature
        if let running, running.feature == f {
            guard let total = expectedMinutes(f) else { return "Checking…" }
            let done = min(total, max(0, Int(now.timeIntervalSince(running.startedAt) / 60)))
            return "Checking… \(done) of \(total) minute\(total == 1 ? "" : "s")"
        }
        guard s.consented else { return "Off: update the helper above to check this" }
        guard let r = s.record else { return waiting ?? "Not checked yet" }
        if r.switchedOffByYou { return "Off: you switched it off" }
        switch r.result {
        case .passed:
            if r.stillCounts(stamp: stamp) {
                if awaitingAnswer { return "Waiting: your answer about the MagSafe light" }
                return on ? "On, checked \(shortDate(r.finishedAt))" : "Off: check it again to switch it on"
            }
            return r.stamp != stamp ? "macOS was updated: checking again" : "Plateau's check changed: checking again"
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

/// The popover's one line while a check runs.
/// What the MagSafe light sheet shows. After Start it waits for this run's own result: a failed or
/// stopped run ends with what happened, and a refused Start says why, both in the sheet.
enum LEDSheet {
    enum Step: Equatable { case intro, watching, question, finished(String), refused(String) }

    static func step(_ record: CheckRecord?, running: Bool, awaiting: Bool, startedAt: Date?, refusal: String?,
                     stamp: String = MachineIdentity.current.stamp) -> Step {
        if awaiting { return .question }
        if running { return .watching }
        guard let startedAt else { return .intro }
        // The helper's clock and the app's are the same Mac's; a second's slack covers rounding.
        if let record, record.finishedAt >= startedAt.addingTimeInterval(-1) {
            let s = SetupFeatureState(feature: .magsafeLED, consented: true, record: record)
            return .finished(SetupRow.words(s, running: nil, waiting: nil, now: record.finishedAt, stamp: stamp))
        }
        if let refusal { return .refused(refusal) }
        return .intro
    }
}

enum SetupBanner {
    static func text(_ f: SetupFeature) -> String {
        let t = SetupRow.title(f)
        // Lower-case the first letter, except for a name ("MagSafe", "Energy Mode", "macOS's").
        let lowered = f == .adapterControl || f == .powerMetrics ? t.prefix(1).lowercased() + t.dropFirst() : t
        return "Checking \(lowered) on this Mac"
    }
}

/// The notifications a new status brings.
enum SetupNotices {
    static func passed(_ f: SetupFeature) -> String { "\(SetupRow.title(f)) is on: it passed its check on this Mac" }
    static func failed(_ f: SetupFeature) -> String { "\(SetupRow.title(f)) didn't pass its check: see Hardware & Safety" }

    /// A pass or a failure that wasn't in `old`. The first status (nil `old`) only sets the baseline;
    /// the MagSafe light's result isn't news either, since the person was there, answering.
    static func news(from old: SetupStatus?, to new: SetupStatus) -> [PlateauNotification] {
        guard let old else { return [] }
        return new.features.compactMap { s -> PlateauNotification? in
            guard s.feature != .magsafeLED, let r = s.record, !r.switchedOffByYou else { return nil }
            let before = old.state(s.feature)?.record
            guard before?.finishedAt != r.finishedAt || before?.result != r.result else { return nil }
            let body: String
            switch r.result {
            case .passed: body = passed(s.feature)
            case .failed: body = failed(s.feature)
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
        case .magsafeLED: return magsafeLED
        }
    }
}
