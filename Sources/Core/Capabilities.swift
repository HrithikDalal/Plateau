import Foundation

/// Which SMC mechanism (if any) this Mac exposes for pausing charging.
/// Key names differ between Apple-silicon firmware generations, so they are probed, never assumed.
public enum ChargeInhibitMethod: String, Codable, Sendable {
    case chte = "CHTE"          // newer firmware: ui32, 1 = inhibit
    case ch0bc = "CH0B+CH0C"    // older firmware: ui8 pair, 2 = inhibit
}

/// Which SMC mechanism (if any) lets the Mac run from battery while plugged in.
public enum AdapterControlMethod: String, Codable, Sendable {
    case chie = "CHIE"          // newer firmware: 0x08 = adapter off
    case ch0i = "CH0I"          // older firmware: 0x01 = adapter off
}

/// Result of a read-only hardware probe (no root needed). Pure data so it can be
/// produced by the app, the helper, or a test fixture.
public struct HardwareProbe: Codable, Equatable, Sendable {
    public var smcAvailable: Bool
    public var chargeInhibit: ChargeInhibitMethod?
    public var adapterControl: AdapterControlMethod?
    public var temperatureKeys: [String]
    public var systemPowerKey: String?
    public var adapterPowerKey: String?
    /// key -> "type/size" or "absent", for the Hardware page.
    public var keyReport: [String: String]

    public init(smcAvailable: Bool = false, chargeInhibit: ChargeInhibitMethod? = nil,
                adapterControl: AdapterControlMethod? = nil,
                temperatureKeys: [String] = [], systemPowerKey: String? = nil,
                adapterPowerKey: String? = nil, keyReport: [String: String] = [:]) {
        self.smcAvailable = smcAvailable
        self.chargeInhibit = chargeInhibit
        self.adapterControl = adapterControl
        self.temperatureKeys = temperatureKeys
        self.systemPowerKey = systemPowerKey
        self.adapterPowerKey = adapterPowerKey
        self.keyReport = keyReport
    }

    public static let none = HardwareProbe()

    /// Architect 8: the probe the app goes by while the helper is connected. The helper runs as root and
    /// is what writes, so what it found for the mechanisms it controls (charge inhibit, charger) wins: it can read keys the app can't. The readings the app takes itself (temperature,
    /// power) stay this probe's: a key root can read may not be readable by the app. The key report adds
    /// the helper's entries.
    ///
    /// Where the helper found nothing, the app's own finding stays. The helper probes once at start and
    /// again only when a write needs a key it hasn't found (E5), so a key it couldn't read at start stays
    /// missing from its replies until something asks for it. Dropping the app's finding there would hide
    /// the feature, so nothing would ever ask. The helper still decides: it refuses a write it can't make.
    public func preferringControls(of helper: HardwareProbe?) -> HardwareProbe {
        guard let helper, helper.smcAvailable else { return self }
        var p = self
        p.smcAvailable = true
        p.chargeInhibit = helper.chargeInhibit ?? chargeInhibit
        p.adapterControl = helper.adapterControl ?? adapterControl
        p.keyReport.merge(helper.keyReport) { mine, theirs in theirs == "absent" ? mine : theirs }
        return p
    }
}

public enum FeatureState: String, Sendable {
    case works = "Works"
    case writeDisabled = "Off: write unverified"
    case needsHelper = "Needs helper"
    case approximate = "Approximate"
    case unsupported = "Not supported on this Mac"
    case notImplemented = "Not implemented"
    /// macOS's own Charge Limit is doing this job; Plateau shows it but doesn't set it.
    case byMacOS = "Held by macOS"
}

extension FeatureState {
    /// The words the UI shows for this state.
    public var displayTitle: String {
        switch self {
        case .writeDisabled: return "Off until checked"
        case .unsupported: return "No verified way here"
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
    case sailing = "Sailing mode"
    case topUp = "Top Up"
    case heatProtection = "Heat protection"
    case stopChargingWhenSleeping = "Stop charging when sleeping"
    case keepLimitWhenClosed = "Keep limit when app is closed"
    case discharge = "Discharge / automatic discharge"
    case calibration = "Calibration"
    case lowPowerMode = "Low Power Mode toggle"
    case highPowerRules = "High Power Mode rules"
    case schedule = "Schedule"
    case powerFlow = "Power flow"
    case hardwarePercentage = "Hardware battery percentage"
    case preventSleepUntilLimit = "Prevent sleep until limit"
    case powerBreakdown = "Per-component power breakdown (SoC/display/USB)"
    case appEnergy = "Apps using significant energy"
    case shortcuts = "Shortcuts actions"
    case asleepControl = "Control while asleep / powered off"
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
    public static func evaluate(probe: HardwareProbe, helperConnected: Bool, policy: WritePolicy = .disabled,
                                macOSLimit: Int? = nil) -> [FeatureStatus] {
        let inhibit = probe.chargeInhibit != nil
        let adapter = probe.adapterControl != nil
        let temp = !probe.temperatureKeys.isEmpty

        /// `present`: key found. `allowed`: policy enables the write.
        func control(_ id: FeatureID, present: Bool, allowed: Bool, missing: String, missingTechnical: String? = nil,
                     detail: String, technical: String? = nil) -> FeatureStatus {
            if !present { return FeatureStatus(id: id, state: .unsupported, detail: missing, technical: missingTechnical) }
            // Without the helper its policy is unknown, and installing it is the first step.
            if !helperConnected {
                return FeatureStatus(id: id, state: .needsHelper,
                                     detail: allowed ? "Allowed, but Plateau's helper isn't running."
                                         : "This Mac has the switch. It needs Plateau's helper, and then a passing check on this Mac before it's allowed (the safety guide, below, has the steps).",
                                     technical: technical)
            }
            if !allowed {
                return FeatureStatus(id: id, state: .writeDisabled,
                                     detail: "This Mac has the switch. It stays off until it's allowed in the helper's root-owned policy, which needs a passing check on this Mac first (the safety guide, below, has the steps).",
                                     technical: technical.map { "\($0). Writing it is off in the root-owned policy." } ?? "Writing it is off in the root-owned policy.")
            }
            return FeatureStatus(id: id, state: .works, detail: detail, technical: technical)
        }
        let noInhibit = "This Mac has no documented way for Plateau to pause charging. Other battery apps may use an undocumented method Plateau hasn't verified. Use macOS's own Charge Limit in System Settings → Battery."
        let noInhibitKey = "No charge-inhibit key (CHTE, CH0B+CH0C) on this firmware."
        let needsPause = "Needs a way to pause charging, which this Mac doesn't have."
        var list: [FeatureStatus] = []

        list.append(FeatureStatus(id: .batteryMonitoring, state: .works,
                                  detail: "Reads the charge, maximum capacity, cycle count, voltage and current. Needs no special permission.",
                                  technical: "IOKit AppleSmartBattery"))
        list.append(FeatureStatus(id: .batteryTemperature, state: temp ? .works : .unsupported,
                                  detail: temp ? "Read from the battery's own temperature sensors." : "No battery temperature sensor found on this Mac.",
                                  technical: temp ? "Read-only SMC keys \(probe.temperatureKeys.joined(separator: ", "))" : "No TB*T key; IOKit doesn't report it on this macOS"))
        if !inhibit, policy.macOSChargeLimit {
            list.append(FeatureStatus(id: .chargeLimit, state: helperConnected ? .works : .needsHelper,
                                      detail: helperConnected
                                        ? "Sets macOS's own Charge Limit (80% to 100%) through the helper. macOS enforces it, also when Plateau is closed."
                                        : "Enabled in policy (sets macOS's own Charge Limit); the root helper is not running."))
        } else if !inhibit, let macOSLimit {
            list.append(FeatureStatus(id: .chargeLimit, state: .byMacOS,
                                      detail: "macOS's own Charge Limit is holding \(macOSLimit)%. macOS enforces it, not Plateau, so it doesn't depend on Plateau running. System Settings → Battery offers 80% to 100%. Plateau reads it; it has no verified way to set it yet."))
        } else {
            list.append(control(.chargeLimit, present: inhibit, allowed: policy.chargeInhibit, missing: noInhibit, missingTechnical: noInhibitKey,
                                detail: "Holds the limit while Plateau runs and the Mac is awake.",
                                technical: "SMC key \(probe.chargeInhibit?.rawValue ?? "-")"))
        }
        // Without a pause switch, macOS's own limit already sails: on Mac16,7 (2026-12-22) it held the
        // battery a point or two under an 80% limit without charging.
        let macOSLimitInUse = macOSLimit != nil || policy.macOSChargeLimit
        if !inhibit, macOSLimitInUse {
            list.append(FeatureStatus(id: .sailing, state: .byMacOS,
                                      detail: "macOS's own Charge Limit already does this: it lets the battery sit a little under the limit without charging again straight away."))
        } else if !inhibit {
            list.append(FeatureStatus(id: .sailing, state: .unsupported, detail: needsPause, technical: noInhibitKey, hidden: true))
        } else {
            list.append(control(.sailing, present: inhibit, allowed: policy.chargeInhibit, missing: needsPause, missingTechnical: noInhibitKey,
                                detail: "Waits for a small drop below the limit before charging again.",
                                technical: probe.chargeInhibit.map { "SMC key \($0.rawValue)" }))
        }
        if !inhibit, policy.macOSChargeLimit {
            list.append(FeatureStatus(id: .topUp, state: helperConnected ? .works : .needsHelper,
                                      detail: "Lifts macOS's Charge Limit to 100% until you unplug or end it, then puts your limit back."))
        } else {
            list.append(control(.topUp, present: inhibit, allowed: policy.chargeInhibit,
                                missing: "Needs a way to pause charging, so there's no Plateau limit to lift.", missingTechnical: noInhibitKey,
                                detail: "Lets the battery charge to 100% until unplugged.",
                                technical: probe.chargeInhibit.map { "SMC key \($0.rawValue)" }))
        }
        if inhibit || !adapter {
            list.append(control(.heatProtection, present: inhibit && temp, allowed: policy.chargeInhibit,
                                missing: temp ? "The temperature is readable, but stopping the charge needs a way to pause charging or switch the charger off." : "Needs a temperature sensor and a way to pause charging.",
                                missingTechnical: noInhibitKey,
                                detail: "Stops charging above the threshold, for at least 5 minutes at a time.",
                                technical: probe.chargeInhibit.map { "SMC key \($0.rawValue)" }))
        } else {
            // No pause switch: the charger switch stops the charge instead (ChargeController, `heatByCharger`).
            list.append(control(.heatProtection, present: temp, allowed: policy.adapterControl,
                                missing: "Needs a battery temperature sensor, which this Mac doesn't have.",
                                detail: "Above the threshold while charging, switches the charger off for 5 minutes, so the Mac runs from the battery and the charge stops; then the charger stays on for at least 5 minutes, so the battery gets charge back between pauses. A load heavier than the charger can still bring the charge down. Starts only at \(ChargeController.heatChargerStart)% or more and never takes the battery to \(ChargeController.heatChargerFloor)% or below; the charger comes back on before sleep and when Plateau quits. Built on the charger switch that was checked on this Mac; heat protection itself hasn't had a live trial yet.",
                                technical: probe.adapterControl.map { "SMC key \($0.rawValue) (the charger switch)" }))
        }
        if inhibit {
            list.append(control(.stopChargingWhenSleeping, present: inhibit, allowed: policy.chargeInhibit, missing: needsPause, missingTechnical: noInhibitKey,
                                detail: "Stops charging just before sleep. Brief wake-ups during sleep aren't covered.",
                                technical: probe.chargeInhibit.map { "SMC key \($0.rawValue)" }))
        } else {
            // The charger must be on before sleep, and macOS's limit (80% at the lowest) works asleep.
            list.append(FeatureStatus(id: .stopChargingWhenSleeping, state: .unsupported, detail: needsPause,
                                      technical: noInhibitKey, hidden: true))
        }
        if !inhibit, macOSLimit != nil || policy.macOSChargeLimit {
            list.append(FeatureStatus(id: .keepLimitWhenClosed, state: .byMacOS,
                                      detail: "macOS's own Charge Limit keeps working after Plateau quits, with nothing to switch on."))
        } else {
            list.append(control(.keepLimitWhenClosed, present: inhibit, allowed: policy.chargeInhibit, missing: needsPause, missingTechnical: noInhibitKey,
                                detail: "The helper keeps charging paused after Plateau quits, until the Mac restarts.",
                                technical: probe.chargeInhibit.map { "SMC key \($0.rawValue)" }))
        }
        list.append(control(.discharge, present: adapter, allowed: policy.adapterControl,
                            missing: "This Mac has no known switch for the charger, so it can't run from the battery while plugged in.",
                            missingTechnical: "No adapter-control key (CHIE, CH0I).",
                            detail: "Runs from the battery while plugged in. The charger always comes back on when Plateau quits, crashes or stops answering, and when the helper starts.",
                            technical: probe.adapterControl.map { "SMC key \($0.rawValue)" }))
        let calibrationSteps = "Charges to 100%, runs down to 10%, charges to 100% again, then returns to the limit."
        list.append(control(.calibration, present: adapter, allowed: policy.adapterControl,
                            missing: "Needs the charger switch for its two discharge steps, which this Mac doesn't have.",
                            missingTechnical: "No adapter-control key (CHIE, CH0I).",
                            detail: inhibit ? calibrationSteps
                                : policy.macOSChargeLimit ? calibrationSteps + " macOS's Charge Limit is lifted to 100% for the run and put back after (not yet tried on this Mac)."
                                : calibrationSteps + " The charge steps need macOS to charge to 100%: turn off macOS's own Charge Limit and Optimized Charging first, or the run stalls.",
                            technical: probe.adapterControl.map { "SMC key \($0.rawValue)" }))
        list.append(FeatureStatus(id: .lowPowerMode,
                                  state: !helperConnected ? .needsHelper : (policy.powerMode ? .works : .writeDisabled),
                                  detail: "Low Power Mode is Energy Mode's Low Power setting, so Plateau switches it once the Energy Mode check has passed. The current state always shows.",
                                  technical: "pmset -b or -c powermode 1 (on) or 0 (off), one power source, run by the helper"))
        list.append(FeatureStatus(id: .highPowerRules,
                                  state: !helperConnected ? .needsHelper : (policy.powerMode ? .works : .writeDisabled),
                                  detail: "On a strong charger and while the battery is cool, Plateau sets Energy Mode to High Power; otherwise back to Automatic. Only when plugging in or the temperature crosses the threshold, never on battery.",
                                  technical: "pmset -c powermode 0 or 2 (the charger only), run by the helper"))
        list.append(FeatureStatus(id: .schedule, state: .works,
                                  detail: "Runs while Plateau is open and the Mac is awake. A task that needs something switched off here is logged as skipped."))
        list.append(FeatureStatus(id: .powerFlow, state: .approximate,
                                  detail: probe.systemPowerKey != nil ? "Battery power is voltage times current. The Mac's draw comes from a read-only sensor."
                                                                      : "Battery power is voltage times current. The Mac's draw is estimated.",
                                  technical: probe.systemPowerKey.map { "Read-only SMC key \($0)" }))
        list.append(FeatureStatus(id: .hardwarePercentage, state: .works,
                                  detail: "The battery's own reading of its charge, before macOS rounds and smooths it.",
                                  technical: "Raw remaining ÷ raw full capacity"))
        list.append(FeatureStatus(id: .preventSleepUntilLimit, state: inhibit ? .works : .unsupported,
                                  detail: inhibit ? "Keeps the Mac from idling to sleep, with no special permission. Closing the lid on battery still sleeps."
                                                  : "Only useful with a limit Plateau can hold itself.",
                                  technical: inhibit ? "IOPM power assertion" : nil,
                                  label: inhibit ? nil : "Not needed here", hidden: !inhibit))
        list.append(FeatureStatus(id: .powerBreakdown,
                                  state: !helperConnected ? .needsHelper : (policy.powerMetrics ? .approximate : .writeDisabled),
                                  detail: "CPU, GPU and Neural Engine power, sampled by the helper about every 10 seconds while Overview shows it. Off until one supervised run has checked powermetrics' output on this Mac. Display and USB aren't covered.",
                                  technical: "/usr/bin/powermetrics -n 1 -i 1000 -s cpu_power,gpu_power -f plist, run by the helper (read-only)"))
        list.append(FeatureStatus(id: .appEnergy, state: .notImplemented, detail: "macOS has no public way to read each app's energy use."))
        list.append(FeatureStatus(id: .shortcuts, state: .approximate,
                                  detail: "No Shortcuts actions of its own (they need full Xcode). Shortcuts can open plateau:// links instead.",
                                  technical: "No App Intents; Open URL"))
        list.append(FeatureStatus(id: .asleepControl, state: .unsupported,
                                  detail: "On Apple silicon nothing runs while the Mac is asleep or off.",
                                  label: "Not possible", hidden: !inhibit))
        return list
    }
}
