import Foundation

/// High Power Mode rules (EnergyModeRules, Core) wired to the helper's `setEnergyMode` (protocol 3).
/// Only with the helper connected and its policy's `powerMode` on (off by default). Shown in Settings.
extension AppModel {
    /// Energy Mode can be switched: the real battery, the helper connected, its policy allowing it.
    /// Never in the simulator, which has no Energy Mode of its own.
    var canSwitchEnergyMode: Bool { launchMode == .normal && !simulation && policy.powerMode && helper == .connected }

    /// The High Power rules are on and can act. While they are, the charger's Energy Mode is theirs:
    /// the Low Power rules' charger action is skipped, so the two never send `lowpowermode` and
    /// `powermode` for the charger on the same plug-in (both change the same macOS setting).
    var energyModeRulesActive: Bool { energyModeRules.enabled && canSwitchEnergyMode }

    /// A change not confirmed by the helper is sent again at most this often.
    static let energyModeRetryInterval: TimeInterval = 30
    /// Tries before giving up until the situation changes (a pmset that always fails mustn't run as
    /// root every 30 s for good: architect r2 minor 3, engineer r2 minor 4).
    static let energyModeMaxTries = 5
    /// After giving up, putting back a High that Plateau set is still tried this often: a High left on
    /// with the battery warm, or with the rules off, mustn't stay for the session (architect r3 minor 2).
    static let energyModePutBackSlowRetry: TimeInterval = 300

    /// One reading's worth of the rules. The first reading after they can act only records.
    ///
    /// Architect r1 M2: the rules fire on transitions, but the heat half must not be missed. So:
    /// - while the helper can't be asked (link error, policy off), the engine is held, not reset, so a
    ///   transition during an outage is acted on when it's back;
    /// - a change is kept until the helper confirms it, and sent again every `energyModeRetryInterval`;
    /// - High that Plateau set is put back to Automatic whenever the rules no longer want High (too warm,
    ///   a weak charger) or are switched off, even with no transition (after a relaunch, say): it's saved.
    func stepEnergyModeRules(_ s: BatterySnapshot) {
        guard canSwitchEnergyMode else { return }
        let now = currentDate()
        let changes = energyModeEngine.step(energyModeRules, pluggedIn: effectivelyPluggedIn,
                                            adapterWatts: s.adapterRatedWatts, temperatureC: s.temperatureC)
        var fresh = false
        // Rules switched off: a High still waiting isn't wanted any more (the put-back below handles High
        // already set).
        if !energyModeRules.enabled, energyModePending?.mode == .high { energyModePending = nil }
        if let c = changes.last {
            energyModePending = c
            energyModeFailures = 0   // a new situation: try again
            fresh = true
        } else if energyModeSetHigh, energyModePending == nil,
                  energyModeFailures < Self.energyModeMaxTries
                    || now.timeIntervalSince(energyModeLastAttempt) >= Self.energyModePutBackSlowRetry || now < energyModeLastAttempt,
                  !energyModeRules.enabled || energyModeEngine.lastSituation == .chargerAutomatic {
            energyModePending = EnergyModeChange(.automatic, .charger)
            fresh = true
        }
        guard let pending = energyModePending,
              fresh || now.timeIntervalSince(energyModeLastAttempt) >= Self.energyModeRetryInterval
                || now < energyModeLastAttempt else { return }
        energyModeLastAttempt = now
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.sendEnergyMode(pending) }
        }
    }

    /// Sets macOS's Energy Mode for one power source through the helper (`pmset -b|-c powermode`).
    func setEnergyMode(_ mode: EnergyMode, source: PowerSourceScope) {
        guard canSwitchEnergyMode else {
            lastActionMessage = "Energy Mode changes are disabled (helper policy)."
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
            guard let read = hooks.readEnergyModes else { return }
            energyModeReading = read()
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
                }
            }
        }
    }

    /// Overview's Energy Mode statistic for the source in use: macOS's reading where there is one;
    /// otherwise only Low Power Mode is known (from macOS's own flag), and the rest is "–".
    var energyModeShown: (value: String, detail: String?) {
        // The source macOS itself says it's on: while Plateau holds the charger off this Mac reports it
        // unplugged and uses its battery settings, as "Low Power Mode now" does (UI r4 m8).
        let scope: PowerSourceScope = (snapshot?.isPluggedIn ?? false) ? .charger : .battery
        let low = snapshot?.lowPowerMode ?? false
        if simulation { return (low ? EnergyMode.low.title : EnergyMode.automatic.title, "simulated") }
        guard let mode = energyModeReading?.mode(for: scope) else {
            // Read and not reported (pmset failed, or printed no powermode line) isn't "not read yet" (UI r4 m7).
            let read = lastEnergyModeRead != .distantPast && !energyModeReadInFlight
            return low ? (EnergyMode.low.title, nil) : ("–", read ? "macOS doesn't report it" : "not read yet")
        }
        // macOS's own Low Power flag is live; a reading can be up to a minute old. Where they disagree the
        // flag wins (UI r4 M3): on means Low Power; off rules Low Power out until the next reading.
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
        helperSend(HelperRequest(command: .setEnergyMode, energyMode: change.mode, energyModeSource: change.source)) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let resp) where resp.ok:
                self.energyModeFailures = 0
                if self.energyModePending == change { self.energyModePending = nil }
                self.energyModeLastSwitched = change
                self.energyModeLastSwitchedAt = self.currentDate()
                if change.source == .charger { self.energyModeSetHigh = change.mode == .high }
                self.lastEnergyModeRead = .distantPast   // show the change at the next reading
            case .success(let resp):
                self.energyModeFailed(change, why: resp.error ?? "the helper refused")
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
}
