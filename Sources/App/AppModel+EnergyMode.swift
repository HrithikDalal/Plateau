import Foundation

/// High Power Mode rules (EnergyModeRules, Core) wired to the helper's `setEnergyMode` (protocol 3).
/// Only with the helper connected and its policy's `powerMode` on (off by default). No views yet.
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
        if let c = changes.last {
            energyModePending = c
            fresh = true
        } else if energyModeSetHigh, energyModePending == nil,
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
                if self.energyModePending == change { self.energyModePending = nil }
                self.energyModeLastSwitched = change
                self.energyModeLastSwitchedAt = self.currentDate()
                if change.source == .charger { self.energyModeSetHigh = change.mode == .high }
            case .success(let resp):
                self.lastActionMessage = "Energy Mode wasn't changed: \(resp.error ?? "the helper refused"). Plateau tries again."
            case .failure:
                self.lastActionMessage = "Energy Mode wasn't changed: the helper didn't answer. Plateau tries again."
            }
        }
    }
}
