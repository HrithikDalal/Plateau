import Foundation

// What each feature needs and whether it works here: the app's words, so not in the helper's build
// (its probe types are in Core/HardwareProbe.swift).

public enum FeatureState: String, Sendable {
    case works = "Works"
    case writeDisabled = "Off: write unverified"
    case needsHelper = "Needs helper"
    case approximate = "Approximate"
    case unsupported = "Not supported on this Mac"
    /// macOS's own Charge Limit is doing this job; Plateau shows it but doesn't set it.
    case byMacOS = "Held by macOS"
}

extension FeatureState {
    /// A control for the feature can do something, exactly or approximately.
    public var canAct: Bool { self == .works || self == .approximate }

    /// The words the UI shows for this state.
    public var displayTitle: String {
        switch self {
        case .writeDisabled: return "Off until checked"
        case .unsupported: return "Not on this Mac"
        default: return rawValue
        }
    }
}

/// The rows of the feature matrix. Code names a feature by its case, so a renamed or misspelled one
/// doesn't compile; the raw value is the row's name as Hardware & Safety shows it.
public enum FeatureID: String, CaseIterable, Sendable {
    case batteryMonitoring = "Battery monitoring"
    case batteryTemperature = "Battery temperature"
    case chargeLimit = "Charge limit"
    case topUp = "Top Up"
    case pauseCharging = "Pause charging"
    case heatProtection = "Heat protection"
    case discharge = "Discharge / automatic discharge"
    case calibration = "Calibration"
    case lowPowerMode = "Low Power Mode toggle"
    case highPowerRules = "High Power Mode rules"
    case schedule = "Schedule"
    case powerFlow = "Power flow"
    case hardwarePercentage = "Hardware battery percentage"
    case powerBreakdown = "Per-component power breakdown (SoC/display/USB)"
    case appEnergy = "Apps using significant energy"
    case shortcuts = "Shortcuts actions"
}

extension FeatureID {
    /// The setup check whose pass switches this feature on (docs/SAFETY.md §2a); nil for a feature that
    /// needs none. Badges name it ("Waiting for charger check") and each setup row lists what it turns on.
    public var setupCheck: SetupFeature? {
        switch self {
        case .chargeLimit, .topUp, .pauseCharging: return .macOSChargeLimit
        case .heatProtection, .discharge, .calibration: return .adapterControl
        case .lowPowerMode, .highPowerRules: return .powerMode
        case .powerBreakdown: return .powerMetrics
        case .batteryMonitoring, .batteryTemperature, .schedule, .powerFlow, .hardwarePercentage, .appEnergy, .shortcuts:
            return nil
        }
    }
}

extension SetupFeature {
    /// The features a pass of this check switches on, in the matrix's order. Heat protection is on both
    /// lists: it holds macOS's limit where that check has passed, else it uses the charger switch.
    public var turnsOn: [FeatureID] {
        FeatureID.allCases.filter { $0.setupCheck == self || ($0 == .heatProtection && self == .macOSChargeLimit) }
    }
}

public struct FeatureStatus: Identifiable, Sendable {
    public let id: FeatureID
    /// The row's name, as shown.
    public var name: String { id.rawValue }
    public let state: FeatureState
    /// Plain words for the UI.
    public let detail: String
    /// Key names and mechanisms, shown as secondary detail on Hardware & Safety.
    public var technical: String? = nil
    /// Badge words for this feature when the state's general words would mislead (nil: the state's).
    public var label: String? = nil
    /// The setup check it waits for on this Mac, where that isn't the feature's usual one.
    public var waitsFor: SetupFeature? = nil
    /// Not listed on this Mac: nothing can do it here and nothing is lost without it. It stays in the
    /// matrix, unusable, so a saved setting for it never steers anything.
    public var hidden: Bool = false

    /// The words its badge shows.
    public var title: String { label ?? state.displayTitle }
}

public enum FeatureMatrix {
    /// Honest per-feature status from: what the read-only probe found, whether the policy enables
    /// writing that mechanism, and whether the helper is running.
    /// `macOSLimit`: the charge limit macOS itself is enforcing (System Settings → Battery), if any.
    /// `simulated`: the simulator's pretend Mac, which has no Energy Mode of its own, so the High Power rules
    /// never act there.
    /// `noHighPower`: macOS reports only Low Power Mode on this Mac, no High Power.
    public static func evaluate(probe: HardwareProbe, helperConnected: Bool, policy: WritePolicy = .disabled,
                                macOSLimit: Int? = nil, simulated: Bool = false,
                                noHighPower: Bool = false) -> [FeatureStatus] {
        let adapter = probe.adapterControl != nil
        let temp = !probe.temperatureKeys.isEmpty

        /// A feature a setup check switches on: waits for the helper, then for the check's pass.
        func gate(_ allowed: Bool) -> FeatureState { !helperConnected ? .needsHelper : allowed ? .works : .writeDisabled }
        /// `present`: key found. `allowed`: policy enables the write.
        func control(_ id: FeatureID, present: Bool, allowed: Bool, missing: String, missingTechnical: String? = nil,
                     detail: String, technical: String? = nil) -> FeatureStatus {
            if !present { return FeatureStatus(id: id, state: .unsupported, detail: missing, technical: missingTechnical) }
            // The row says what the feature does; its badge says what it waits for: the helper (installing
            // it is the first step, and without it the policy is unknown), then its check on this Mac.
            return FeatureStatus(id: id, state: gate(allowed), detail: detail, technical: technical)
        }
        let noPauseKey = "No documented key to pause charging on this firmware."
        var list: [FeatureStatus] = []

        list.append(FeatureStatus(id: .batteryMonitoring, state: .works,
                                  detail: "Reads the charge, maximum capacity, cycle count, voltage and current. Needs no special permission.",
                                  technical: "IOKit AppleSmartBattery"))
        list.append(FeatureStatus(id: .batteryTemperature, state: temp ? .works : .unsupported,
                                  detail: temp ? "Read from the battery's own temperature sensors." : "No battery temperature sensor found on this Mac.",
                                  technical: temp ? "Read-only SMC keys \(probe.temperatureKeys.joined(separator: ", "))" : "No TB*T key; IOKit doesn't report it on this macOS"))
        // There's no pause key here: the limit is macOS's own Charge Limit, which Plateau sets through the
        // helper once the macOS Charge Limit check has passed. Until then macOS holds whatever it has.
        let limitTechnical = "macOS's Charge Limit preferences, set by the helper; read with pmset -g battlimit"
        if let macOSLimit, !policy.macOSChargeLimit {
            list.append(FeatureStatus(id: .chargeLimit, state: .byMacOS,
                                      detail: "macOS's own Charge Limit is holding \(macOSLimit)%, also when Plateau is closed. System Settings → Battery → Charging offers 80% to 100%. Plateau can change it from here once its helper has checked it on this Mac.",
                                      technical: limitTechnical))
        } else {
            list.append(FeatureStatus(id: .chargeLimit, state: gate(policy.macOSChargeLimit),
                                      detail: "Sets macOS's own Charge Limit (\(LimitInput.macOSRange.lowerBound)% to 100%). macOS keeps it, also when Plateau is closed.",
                                      technical: limitTechnical))
        }
        list.append(FeatureStatus(id: .topUp, state: gate(policy.macOSChargeLimit),
                                  detail: "Lifts macOS's Charge Limit to 100% once, until you unplug or stop it, then puts your limit back.",
                                  technical: limitTechnical))
        let lowest = LimitInput.macOSRange.lowerBound
        list.append(FeatureStatus(id: .pauseCharging, state: gate(policy.macOSChargeLimit),
                                  detail: "Stops charging about where it is, from \(lowest)%, while the Mac runs from the charger: holds macOS's Charge Limit there until you resume, unplug or quit Plateau, then puts your limit back.",
                                  technical: limitTechnical))
        if temp && policy.macOSChargeLimit {
            // macOS's limit stops the charge (ChargeController, step 5); the charger switch where it can't.
            let under = adapter && policy.adapterControl
                ? " Under \(lowest)%, which macOS takes no limit for, it switches the charger off for 5 minutes at a time instead, never at \(ChargeController.heatChargerFloor)% or below."
                : " Under \(lowest)% it can't, because macOS takes no lower limit."
            list.append(FeatureStatus(id: .heatProtection, state: gate(true),
                                      detail: "Above the threshold while charging, holds macOS's Charge Limit at the charge until the battery has cooled, at least 5 minutes, while the Mac runs from the charger; then it puts your limit back." + under + " It hasn't been tried on a warm battery yet.",
                                      technical: limitTechnical))
        } else if !adapter {
            list.append(FeatureStatus(id: .heatProtection, state: temp ? gate(false) : .unsupported,
                                      detail: temp ? "Stops charging while the battery is warmer than the threshold, once the macOS Charge Limit check has passed on this Mac."
                                                   : "Needs a battery temperature sensor, which this Mac doesn't have.",
                                      technical: noPauseKey, waitsFor: .macOSChargeLimit))
        } else {
            // The charger switch stops the charge (ChargeController, step 5).
            list.append(control(.heatProtection, present: temp, allowed: policy.adapterControl,
                                missing: "Needs a battery temperature sensor, which this Mac doesn't have.",
                                detail: "Above the threshold while charging, switches the charger off for 5 minutes, so the Mac runs from the battery and the charge stops; then the charger stays on for at least 5 minutes, so the battery gets charge back between pauses. A load heavier than the charger can still bring the charge down. Starts only at \(ChargeController.heatChargerStart)% or more and never takes the battery to \(ChargeController.heatChargerFloor)% or below; the charger comes back on before sleep and when Plateau quits. " + (policy.adapterControl ? "Built on the charger switch, which passed its check on this Mac; heat protection itself hasn't been tried on a warm battery yet." : "Uses the charger switch once its check has passed on this Mac."),
                                technical: probe.adapterControl.map { "SMC key \($0.rawValue) (the charger switch)" }))
        }
        list.append(control(.discharge, present: adapter, allowed: policy.adapterControl,
                            missing: "This Mac has no known switch for the charger, so it can't run from the battery while plugged in.",
                            missingTechnical: "No adapter-control key (CHIE).",
                            detail: "Runs from the battery while plugged in. The charger always comes back on when Plateau quits, crashes or stops answering, and when the helper starts.",
                            technical: probe.adapterControl.map { "SMC key \($0.rawValue)" }))
        let calibrationSteps = "Charges to 100%, runs down to 10%, charges to 100% again, then returns to the limit."
        list.append(control(.calibration, present: adapter, allowed: policy.adapterControl,
                            missing: "Needs the charger switch for its two discharge steps, which this Mac doesn't have.",
                            missingTechnical: "No adapter-control key (CHIE).",
                            detail: policy.macOSChargeLimit ? calibrationSteps + " macOS's Charge Limit is lifted to 100% for the two charge steps and put back after each. A full run hasn't been tried yet."
                                : calibrationSteps + " The charge steps need macOS to charge to 100%. Once the macOS Charge Limit check has passed, Plateau lifts the limit for them; until then, turn off macOS's Charge Limit and Optimized Charging first, or the run stalls.",
                            technical: probe.adapterControl.map { "SMC key \($0.rawValue)" }))
        list.append(FeatureStatus(id: .lowPowerMode, state: gate(policy.powerMode),
                                  detail: "Switches Low Power Mode, which is Energy Mode's Low Power setting. The current state always shows.",
                                  technical: "pmset -b or -c \(noHighPower ? "lowpowermode" : "powermode") 1 (on) or 0 (off), one power source, run by the helper"))
        let highPower = "pmset -c powermode 0 or 2 (the charger only), run by the helper"
        list.append(simulated
            ? FeatureStatus(id: .highPowerRules, state: .unsupported,
                            detail: "The simulator has no Energy Mode of its own, so the High Power rules stay off here. Open Plateau normally to see whether they can run on this Mac.",
                            technical: highPower, label: "Not in the simulator")
            : noHighPower
            ? FeatureStatus(id: .highPowerRules, state: .unsupported,
                            detail: "This Mac has no High Power Mode. Low Power Mode still works.",
                            technical: "pmset -g custom lists lowpowermode but no powermode")
            : FeatureStatus(id: .highPowerRules, state: gate(policy.powerMode),
                            detail: "On a strong charger and while the battery is cool, Plateau sets Energy Mode to High Power; otherwise back to Automatic. Only when plugging in or the temperature crosses the threshold, never on battery.",
                            technical: highPower))
        list.append(FeatureStatus(id: .schedule, state: .works,
                                  detail: "Runs while Plateau is open and the Mac is awake. A task that needs something switched off here has no effect, and the task history says why."))
        list.append(FeatureStatus(id: .powerFlow, state: .approximate,
                                  detail: probe.systemPowerKey != nil ? "Battery power is voltage times current. The Mac's draw comes from a read-only sensor."
                                                                      : "Battery power is voltage times current. The Mac's draw is estimated.",
                                  technical: probe.systemPowerKey.map { "Read-only SMC key \($0)" }))
        list.append(FeatureStatus(id: .hardwarePercentage, state: .works,
                                  detail: "The battery's own reading of its charge, before macOS rounds and smooths it.",
                                  technical: "Raw remaining ÷ raw full capacity"))
        list.append(FeatureStatus(id: .powerBreakdown,
                                  state: !helperConnected ? .needsHelper : (policy.powerMetrics ? .approximate : .writeDisabled),
                                  detail: "CPU, GPU and Neural Engine power, sampled by the helper about every 10 seconds while Overview shows it. Display and USB aren't covered.",
                                  technical: "/usr/bin/powermetrics -n 1 -i 1000 -s cpu_power,gpu_power -f plist, run by the helper (read-only)"))
        list.append(FeatureStatus(id: .appEnergy, state: .approximate,
                                  detail: "Each app's energy impact, the score Activity Monitor shows. A relative number, not watts.",
                                  technical: "/usr/bin/top -o power (read-only, no privileges)"))
        list.append(FeatureStatus(id: .shortcuts, state: .works,
                                  detail: "The Shortcuts app can control Plateau by opening plateau:// links. Plateau adds no actions of its own there.",
                                  technical: "No App Intents; Open URL"))
        return list
    }
}
