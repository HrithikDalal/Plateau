import Foundation

/// High Power Mode rules (EnergyModeRules, Core) wired to the helper's `setEnergyMode` (protocol 3).
/// Only with the helper connected and its policy's `powerMode` on (off by default). Shown in Settings.
extension AppModel {
    /// Energy Mode can be switched: the real battery, the helper connected, its policy allowing it.
    /// Never in the simulator, which has no Energy Mode of its own.
    var canSwitchEnergyMode: Bool { launchMode == .normal && !simulation && policy.powerMode && helper == .connected }

    /// macOS reports no High Power here (`EnergyModeReading.onlyLowPower`): only Low Power on or off.
    var hasNoHighPower: Bool { energyModeReading?.onlyLowPower == true }
    var canSwitchHighPower: Bool { canSwitchEnergyMode && !hasNoHighPower }

    /// The High Power rules are on and can act. While they are, the charger's Energy Mode is theirs:
    /// the Low Power rules' charger action is skipped, so the two never send `lowpowermode` and
    /// `powermode` for the charger on the same plug-in (both change the same macOS setting).
    var energyModeRulesActive: Bool { energyModeRules.enabled && canSwitchHighPower }

    /// A change not confirmed by the helper is sent again at most this often.
    static let energyModeRetryInterval: TimeInterval = 30
    /// Tries before giving up until the situation changes (a pmset that always fails mustn't run as
    /// root every 30 s for good).
    static let energyModeMaxTries = 5
    /// After giving up, putting back a High that Plateau set is still tried this often: a High left on
    /// with the battery warm, or with the rules off, mustn't stay for the session.
    static let energyModePutBackSlowRetry: TimeInterval = 300

    /// One reading's worth of the rules. The first reading after they can act only records.
    ///
    /// The rules fire on transitions, but the heat half must not be missed. So:
    /// - while the helper can't be asked (link error, policy off), the engine is held, not reset, so a
    ///   transition during an outage is acted on when it's back;
    /// - a change is kept until the helper confirms it, and sent again every `energyModeRetryInterval`;
    /// - High that Plateau set is put back to Automatic whenever the rules no longer want High (too warm,
    ///   a weak charger) or are switched off, even with no transition (after a relaunch, say): it's saved.
    ///   Only Plateau's own High, though: macOS is read again first, and a charger it shows in another
    ///   mode (chosen in System Settings, or Low Power from Plateau) is left as it is (`putBack`).
    func stepEnergyModeRules(_ s: BatterySnapshot) {
        guard canSwitchHighPower else { return }
        let now = currentDate()
        let changes = energyModeEngine.step(energyModeRules, pluggedIn: effectivelyPluggedIn,
                                            adapterWatts: s.adapterRatedWatts, temperatureC: s.temperatureC)
        var fresh = false
        // Rules switched off: a High still waiting isn't wanted any more (the put-back below handles High
        // already set).
        if !energyModeRules.enabled, energyModePending?.mode == .high { energyModePending = nil }
        let putBackWanted = energyModeSetHigh && (!energyModeRules.enabled || energyModeEngine.lastSituation == .chargerAutomatic)
        if !putBackWanted { energyModePutBackSince = nil }
        else if energyModePutBackSince.map({ now < $0 }) ?? true { energyModePutBackSince = now }
        if let c = changes.last {
            energyModePending = c
            energyModeFailures = 0   // a new situation: try again
            fresh = true
        } else if putBackWanted, energyModePending == nil,
                  energyModeFailures < Self.energyModeMaxTries
                    || now.timeIntervalSince(energyModeLastAttempt) >= Self.energyModePutBackSlowRetry || now < energyModeLastAttempt {
            switch Self.putBack(.high, on: .charger, energyModeReading, startedAt: energyModeReadingStartedAt,
                                changedAt: energyModeChangedAt, wantedSince: energyModePutBackSince ?? now) {
            case .send:
                energyModePending = EnergyModeChange(.automatic, .charger)
                fresh = true
            case .dropMark:
                energyModeSetHigh = false      // another mode was chosen since: that choice stays
            case .waitForReading:
                if !energyModeReadInFlight { lastEnergyModeRead = .distantPast }   // read at the next tick
            }
        }
        guard let pending = energyModePending,
              fresh || now.timeIntervalSince(energyModeLastAttempt) >= Self.energyModeRetryInterval
                || now < energyModeLastAttempt,
              !setupCheckInProgress(now: now) else { return }   // the helper refuses until it ends: wait
        energyModeLastAttempt = now
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.sendEnergyMode(pending) }
        }
    }

    /// A Low Power rule's change the helper hasn't confirmed, and how many tries have failed.
    struct LowPowerWaiting: Equatable {
        var change: LowPowerChange
        var failures = 0
        /// The low-battery rule's Low Power: what the battery had before it, kept once it's confirmed.
        var lowRuleBefore: EnergyMode?
        /// Putting back the low-battery rule's Low Power, to this mode.
        var putBackTo: EnergyMode?
    }

    /// The Low Power rules' changes on the real Mac (the simulator's go straight to the pretend battery).
    /// Low Power Mode is an Energy Mode change, so they're kept like the High Power rules' (SAFETY: "Energy
    /// Mode change keeps failing"): sent again every 30 s until the helper confirms, each at most five
    /// times, and only while the situation they were made for lasts. While a setup check runs the helper
    /// refuses them all (a check can take 15 minutes), so they wait without using up tries.
    ///
    /// The low-battery rule's Low Power is Plateau's to put back, like the High Power rules' High: what the
    /// battery had before is saved (`lowRuleBatteryBefore`) and put back whenever the battery is above the
    /// low level or on the charger, even with no change of situation (after a relaunch, say). Only if
    /// macOS still shows the battery in Low Power, though (`putBack`): a mode chosen since is left.
    func stepLowPowerRules(_ changes: [LowPowerChange], situation: LowPowerRules.Situation?, situationChanged: Bool) {
        let now = currentDate()
        if situationChanged { lowPowerPending = [] }
        if !lowPowerRules.enabled { lowRuleSent = false; lowRuleBatteryBefore = nil }   // the rules forget what they did when switched off
        var fresh = false
        for c in changes where !(lowRuleBatteryBefore != nil && c == LowPowerChange(false, .battery)) {   // put back below
            var w = LowPowerWaiting(change: c)
            if c == LowPowerChange(true, .battery), situation == .batteryLow {
                let current = energyModeReadingStartedAt.map { $0 >= energyModeChangedAt } == true
                let read = current ? energyModeReading?.battery : nil
                w.lowRuleBefore = read.flatMap { $0 == .low ? nil : $0 } ?? lowRuleBatteryBefore ?? .automatic
            }
            lowPowerPending.removeAll { $0.change.source == c.source }
            lowPowerPending.append(w)
            fresh = true
        }
        let putBackWanted = lowRuleBatteryBefore != nil && situation != nil && situation != .batteryLow
        if !putBackWanted { lowRulePutBackSince = nil }
        else if lowRulePutBackSince.map({ now < $0 }) ?? true { lowRulePutBackSince = now }
        if putBackWanted, let before = lowRuleBatteryBefore, !lowPowerPending.contains(where: { $0.change.source == .battery }) {
            if lowPowerRules.wanted(in: .battery) == true {
                lowRuleBatteryBefore = nil   // the battery rule wants Low Power there: it's that rule's now
            } else if lowRulePutBackGaveUpAt.map({ now.timeIntervalSince($0) >= Self.energyModePutBackSlowRetry || now < $0 }) ?? true {
                switch Self.putBack(.low, on: .battery, energyModeReading, startedAt: energyModeReadingStartedAt,
                                    changedAt: energyModeChangedAt, wantedSince: lowRulePutBackSince ?? now) {
                case .send:
                    // After giving up, one try each time.
                    let failures = lowRulePutBackGaveUpAt == nil ? 0 : Self.energyModeMaxTries - 1
                    lowPowerPending.append(LowPowerWaiting(change: LowPowerChange(false, .battery), failures: failures, putBackTo: before))
                    fresh = true
                case .dropMark:
                    lowRuleBatteryBefore = nil   // another mode was chosen since: that choice stays
                case .waitForReading:
                    if !energyModeReadInFlight { lastEnergyModeRead = .distantPast }   // read at the next tick
                }
            }
        }
        guard !lowPowerPending.isEmpty,
              fresh || now.timeIntervalSince(lowPowerLastAttempt) >= Self.energyModeRetryInterval || now < lowPowerLastAttempt,
              !setupCheckInProgress(now: now) else { return }
        lowPowerLastAttempt = now
        let waiting = lowPowerPending
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.simulation else { return }
                for w in waiting { self.sendLowPowerRule(w) }
            }
        }
    }

    private func sendLowPowerRule(_ w: LowPowerWaiting) {
        if w.lowRuleBefore != nil { lowRuleSent = true }
        setLowPowerMode(w.change.on, source: w.change.source, byRule: true, offMode: w.putBackTo ?? .automatic) { [weak self] why in
            guard let self else { return }
            // Kept also when the Mac was plugged in before the answer came, or none came: the helper may have
            // switched it, and the put-back asks macOS first.
            if let before = w.lowRuleBefore, self.lowRuleSent { self.lowRuleSent = false; self.lowRuleBatteryBefore = before }
            guard let i = self.lowPowerPending.firstIndex(where: { $0.change == w.change }) else { return }
            guard let why else {
                self.lowPowerPending.remove(at: i)
                // The low-battery rule's Low is Plateau's to put back; any other rule change on battery replaces it.
                if w.lowRuleBefore == nil, w.change.source == .battery { self.lowRuleBatteryBefore = nil }
                return
            }
            self.lowPowerPending[i].failures += 1
            if self.lowPowerPending[i].failures >= Self.energyModeMaxTries {
                self.lowPowerPending.remove(at: i)
                if w.putBackTo != nil {
                    self.lowRulePutBackGaveUpAt = self.currentDate()
                    let minutes = Int(Self.energyModePutBackSlowRetry / 60)
                    self.lastActionMessage = "Low Power Mode wasn't turned off on battery: \(why). Plateau tries again every \(minutes) minutes."
                    return
                }
                self.lastActionMessage = "Low Power Mode wasn't changed after \(Self.energyModeMaxTries) tries: \(why). Plateau stops trying until you plug in, unplug or the battery reaches the low level."
            } else {
                self.lastActionMessage = "Low Power Mode wasn't changed: \(why). Plateau tries again."
            }
        }
    }

    enum PutBack: Equatable { case send, dropMark, waitForReading }

    /// Whether to put back a mode Plateau set on `source` (the High Power rules' High on the charger, the
    /// low-battery rule's Low on battery), by macOS's reading. It counts only if its read started after
    /// Plateau's last confirmed change (an older one can't tell that the mode is gone) and since the
    /// put-back was wanted (so a mode chosen a moment ago is seen). A source read in another mode isn't
    /// Plateau's any more. Read with nothing reported for the source: put back, as before readings existed.
    static func putBack(_ set: EnergyMode, on source: PowerSourceScope, _ reading: EnergyModeReading?,
                        startedAt: Date?, changedAt: Date, wantedSince: Date) -> PutBack {
        guard let startedAt, startedAt >= changedAt, startedAt >= wantedSince else { return .waitForReading }
        guard let mode = reading?.mode(for: source) else { return .send }
        return mode == set ? .send : .dropMark
    }

    /// A change the helper confirmed. Anything but High on the charger replaces whatever High was there,
    /// so that High isn't Plateau's to put back any more.
    func energyModeChanged(_ source: PowerSourceScope, toHigh: Bool = false) {
        energyModeChangedAt = currentDate()
        lastEnergyModeRead = .distantPast   // read again at the next tick, so the change shows
        if source == .charger && !toHigh { energyModeSetHigh = false }
    }

    /// Sets macOS's Energy Mode for one power source through the helper (`pmset -b|-c powermode`).
    func setEnergyMode(_ mode: EnergyMode, source: PowerSourceScope) {
        guard mode == .high ? canSwitchHighPower : canSwitchEnergyMode else {
            lastActionMessage = "Energy Mode wasn't changed: \(unavailableReason(.highPowerRules).full.lowercasedFirst)."
            return
        }
        sendEnergyMode(EnergyModeChange(mode, source))
    }

    /// How often macOS's Energy Mode is re-read (read-only `pmset -g custom`).
    static let energyModeReadInterval: TimeInterval = 60

    /// Re-reads macOS's Energy Mode at most once a minute, and soon after Plateau changes it.
    func refreshEnergyModeReading(now: Date) {
        guard !energyModeReadInFlight,
              now.timeIntervalSince(lastEnergyModeRead) >= Self.energyModeReadInterval || now < lastEnergyModeRead else { return }
        lastEnergyModeRead = now
        if let hooks {
            // Tests without a reader: read, and nothing reported.
            if let read = hooks.readEnergyModes { energyModeReading = read() }
            energyModeReadingStartedAt = now
            return
        }
        energyModeReadInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let reading = EnergyModeReader.read()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.energyModeReadInFlight = false
                    self.energyModeReading = reading
                    self.energyModeReadingStartedAt = now
                }
            }
        }
    }

    /// Overview's Energy Mode statistic for the source in use: macOS's reading where there is one;
    /// otherwise only Low Power Mode is known (from macOS's own flag), and the rest is "–".
    var energyModeShown: (value: String, detail: String?) {
        // The source macOS itself says it's on: while Plateau holds the charger off this Mac reports it
        // unplugged and uses its battery settings, as "Low Power Mode now" does.
        let scope: PowerSourceScope = (snapshot?.isPluggedIn ?? false) ? .charger : .battery
        let low = snapshot?.lowPowerMode ?? false
        if simulation { return (low ? EnergyMode.low.title : EnergyMode.automatic.title, "simulated") }
        guard let mode = energyModeReading?.mode(for: scope) else {
            // Read and not reported (pmset failed, or printed no powermode line) isn't "not read yet".
            let read = lastEnergyModeRead != .distantPast && !energyModeReadInFlight
            return low ? (EnergyMode.low.title, nil) : ("–", read ? "macOS doesn't report it" : "not read yet")
        }
        // macOS's own Low Power flag is live; a reading can be up to a minute old. Where they disagree the
        // flag wins: on means Low Power; off rules Low Power out until the next reading.
        if low && mode != .low { return (EnergyMode.low.title, scope == .charger ? "on the charger" : "on battery") }
        if !low && mode == .low { return ("–", "updating") }
        let bySource = scope == .charger ? "on the charger" : "on battery"
        // Plateau's own High (saved, so it survives a relaunch) is named as Plateau's.
        let byPlateau = scope == .charger && mode == .high && energyModeSetHigh
        return (mode.title, byPlateau ? "set by Plateau" : bySource)
    }

    /// "High Power on the charger, Automatic on battery", or nil before a reading.
    var energyModeNowText: String? {
        if simulation { return "Read from macOS when Plateau runs on the real battery" }
        guard let r = energyModeReading, r.battery != nil || r.charger != nil else { return nil }
        return "\(r.charger?.title ?? "Unknown") on the charger, \(r.battery?.title ?? "unknown") on battery"
    }

    /// "Last switched to High Power on the charger at 14:32", or nil before any change this session.
    var energyModeLastSwitchText: String? {
        guard let c = energyModeLastSwitched, let at = energyModeLastSwitchedAt else { return nil }
        return "Last switched to \(c.mode.title) \(c.source == .charger ? "on the charger" : "on battery") at \(at.formatted(date: .omitted, time: .shortened))."
    }

    private func sendEnergyMode(_ change: EnergyModeChange) {
        // High over a charger macOS already shows in High Power (chosen in System Settings, as on this Mac)
        // changes nothing, so it isn't Plateau's to put back later.
        let alreadyHigh = change == EnergyModeChange(.high, .charger) && !energyModeSetHigh
            && energyModeReadingStartedAt.map { $0 >= energyModeChangedAt } == true && energyModeReading?.charger == .high
        helperSend(HelperRequest(command: .setEnergyMode, energyMode: change.mode, energyModeSource: change.source)) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let resp) where resp.ok:
                self.energyModeFailures = 0
                if self.energyModePending == change { self.energyModePending = nil }
                self.energyModeLastSwitched = change
                self.energyModeLastSwitchedAt = self.currentDate()
                self.energyModeChanged(change.source, toHigh: change.mode == .high)
                if change.source == .charger && change.mode == .high { self.energyModeSetHigh = self.energyModeSetHigh || !alreadyHigh }
            case .success(let resp):
                self.energyModeFailed(change, why: resp.error?.withoutFullStop ?? "the helper refused")
            case .failure:
                self.energyModeFailed(change, why: "the helper didn't answer")
            }
        }
    }

    private func energyModeFailed(_ change: EnergyModeChange, why: String) {
        energyModeFailures += 1
        if energyModeFailures >= Self.energyModeMaxTries {
            if energyModePending == change { energyModePending = nil }
            if change == EnergyModeChange(.automatic, .charger) && energyModeSetHigh {
                let minutes = Int(Self.energyModePutBackSlowRetry / 60)
                lastActionMessage = "High Power Mode wasn't put back to Automatic: \(why). Plateau tries again every \(minutes) minutes."
                return
            }
            lastActionMessage = "Energy Mode wasn't changed after \(Self.energyModeMaxTries) tries: \(why). Plateau stops trying until you plug in, unplug or the temperature crosses the threshold."
        } else {
            lastActionMessage = "Energy Mode wasn't changed: \(why). Plateau tries again."
        }
    }

    /// Turns Low Power Mode on or off for one power source. macOS keeps Energy Mode per source, and the
    /// other source's setting (High Power on the charger, say) is the user's. No source: the one in use,
    /// as macOS reports it (not counting a charger Plateau has switched off as connected).
    /// `completion` gets the helper's answer: nil when it changed, else why not (a scheduled task logs it).
    /// `byRule`: a Low Power rule's change (AppModel+EnergyMode.swift). Any other call is the user's (a
    /// switch, a scheduled task, a link): their newest choice for that source, so a rule's change still
    /// waiting there is dropped, and so is the low-battery rule's Low Power to put back on battery.
    /// `offMode`: the mode "off" sets (Automatic but for the low-battery rule's put-back).
    func setLowPowerMode(_ on: Bool, source: PowerSourceScope? = nil, byRule: Bool = false, offMode: EnergyMode = .automatic,
                         completion: ((String?) -> Void)? = nil) {
        // Without a reading the power source in use isn't known.
        if source == nil && !simulation && snapshot == nil {
            say("Low Power Mode wasn't changed: Plateau can't read the battery, so it doesn't know which power source is in use.")
            completion?("the battery can't be read")
            return
        }
        let inUse: PowerSourceScope = (snapshot?.isPluggedIn ?? false) ? .charger : .battery
        let source = source ?? inUse
        if !byRule && !simulation {
            lowPowerPending.removeAll { $0.change.source == source }
            if source == .battery { lowRuleSent = false; lowRuleBatteryBefore = nil }
        }
        if simulation {
            // The simulator keeps one setting: only a change for the source in use shows.
            if source == inUse { sim.lowPowerMode = on }
            tick(advanceSimulation: false); completion?(nil); return
        }
        guard canSwitchEnergyMode else {
            let why = unavailableReason(.lowPowerMode).full.lowercasedFirst
            say("Low Power Mode wasn't changed: \(why).")
            completion?(why)
            return
        }
        // Low Power Mode is Energy Mode's Low Power. Off means Automatic, but only over Low Power: a
        // source that already has it off (High Power, say) stays as it is. Two signals say whether it's
        // on: macOS's live flag, for the source in use, and the Energy Mode reading, up to a minute old.
        // Either one saying "on" is enough to send; nothing is sent only when the reading says it's off
        // and the flag doesn't disagree, or with no reading when the flag says off.
        let flagLow: Bool? = source == inUse ? snapshot?.lowPowerMode : nil
        let readingLow: Bool? = energyModeReading?.mode(for: source).map { $0 == .low }
        let alreadyOff = flagLow != true && (readingLow == false || (readingLow == nil && flagLow == false))
        if !on, alreadyOff {
            completion?(nil)
            return
        }
        let mode: EnergyMode = on ? .low : offMode
        helperSend(HelperRequest(command: .setEnergyMode, energyMode: mode, energyModeSource: source)) { [weak self] r in
            var why: String?
            switch r {
            case .success(let resp) where !resp.ok: why = resp.error?.withoutFullStop ?? "the helper refused"
            case .failure: why = "the helper didn't answer"
            default: break
            }
            if let why { self?.lastActionMessage = "Low Power Mode wasn't changed: \(why)." }
            else {
                self?.energyModeChanged(source)
                // The newest choice for this source: a High Power rule's change still being retried there
                // (a put-back, say) gives way to it.
                if self?.energyModePending?.source == source { self?.energyModePending = nil }
            }
            self?.tick(advanceSimulation: false)
            completion?(why)
        }
    }
}
