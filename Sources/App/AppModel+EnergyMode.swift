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

    /// One reading's worth of the rules. The first reading after they can act only records.
    func stepEnergyModeRules(_ s: BatterySnapshot) {
        guard canSwitchEnergyMode else { energyModeEngine = EnergyModeRuleEngine(); return }
        let changes = energyModeEngine.step(energyModeRules, pluggedIn: effectivelyPluggedIn,
                                            adapterWatts: s.adapterRatedWatts, temperatureC: s.temperatureC)
        guard !changes.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { for c in changes { self?.setEnergyMode(c.mode, source: c.source) } }
        }
    }

    /// Sets macOS's Energy Mode for one power source through the helper (`pmset -b|-c powermode`).
    func setEnergyMode(_ mode: EnergyMode, source: PowerSourceScope) {
        guard canSwitchEnergyMode else {
            lastActionMessage = "Energy Mode changes are disabled (helper policy)."
            return
        }
        helperSend(HelperRequest(command: .setEnergyMode, energyMode: mode, energyModeSource: source)) { [weak self] r in
            switch r {
            case .success(let resp) where !resp.ok:
                self?.lastActionMessage = "Energy Mode wasn't changed: \(resp.error ?? "the helper refused")."
            case .failure:
                self?.lastActionMessage = "Energy Mode wasn't changed: the helper didn't answer."
            default: break
            }
        }
    }
}
