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
    public var magsafeLED: Bool
    public var temperatureKeys: [String]
    public var systemPowerKey: String?
    public var adapterPowerKey: String?
    /// key -> "type/size" or "absent", for the Hardware page.
    public var keyReport: [String: String]

    public init(smcAvailable: Bool = false, chargeInhibit: ChargeInhibitMethod? = nil,
                adapterControl: AdapterControlMethod? = nil, magsafeLED: Bool = false,
                temperatureKeys: [String] = [], systemPowerKey: String? = nil,
                adapterPowerKey: String? = nil, keyReport: [String: String] = [:]) {
        self.smcAvailable = smcAvailable
        self.chargeInhibit = chargeInhibit
        self.adapterControl = adapterControl
        self.magsafeLED = magsafeLED
        self.temperatureKeys = temperatureKeys
        self.systemPowerKey = systemPowerKey
        self.adapterPowerKey = adapterPowerKey
        self.keyReport = keyReport
    }

    public static let none = HardwareProbe()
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

public struct FeatureStatus: Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let state: FeatureState
    public let detail: String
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
        func control(_ name: String, present: Bool, allowed: Bool, missing: String, detail: String) -> FeatureStatus {
            if !present { return FeatureStatus(name: name, state: .unsupported, detail: missing) }
            if !allowed {
                return FeatureStatus(name: name, state: .writeDisabled,
                                     detail: "Key present, but presence doesn't prove what writing it does. Disabled until verified on this Mac and enabled in the root-owned policy (docs/SAFETY.md).")
            }
            if !helperConnected { return FeatureStatus(name: name, state: .needsHelper, detail: "Enabled in policy; the root helper is not running.") }
            return FeatureStatus(name: name, state: .works, detail: detail)
        }
        let noInhibit = "No documented charge-inhibit key (CHTE / CH0B+CH0C) on this firmware. Other battery apps may pause charging by an undocumented method that Plateau hasn't verified. Use macOS's own Charge Limit (System Settings → Battery), or that app."
        var list: [FeatureStatus] = []

        list.append(FeatureStatus(name: "Battery monitoring", state: .works,
                                  detail: "IOKit AppleSmartBattery: percentage, health, cycles, voltage, current. No privileges needed."))
        list.append(FeatureStatus(name: "Battery temperature", state: temp ? .works : .unsupported,
                                  detail: temp ? "Read-only SMC sensors \(probe.temperatureKeys.joined(separator: ", "))." : "No battery temperature sensor key found; IOKit doesn't report it on this macOS."))
        if !inhibit, policy.macOSChargeLimit {
            list.append(FeatureStatus(name: "Charge limit", state: helperConnected ? .works : .needsHelper,
                                      detail: helperConnected
                                        ? "Sets macOS's own Charge Limit (80% to 100%) through the helper. macOS enforces it, also when Plateau is closed."
                                        : "Enabled in policy (sets macOS's own Charge Limit); the root helper is not running."))
        } else if !inhibit, let macOSLimit {
            list.append(FeatureStatus(name: "Charge limit", state: .byMacOS,
                                      detail: "macOS's own Charge Limit is holding \(macOSLimit)%. macOS enforces it, not Plateau, so it doesn't depend on Plateau running. System Settings → Battery offers 80% to 100%. Plateau reads it; it has no verified way to set it yet."))
        } else {
            list.append(control("Charge limit", present: inhibit, allowed: policy.chargeInhibit, missing: noInhibit,
                                detail: "Via \(probe.chargeInhibit?.rawValue ?? "-"). Active only while Plateau runs and the Mac is awake."))
        }
        list.append(control("Sailing mode", present: inhibit, allowed: policy.chargeInhibit, missing: "Needs a charge-inhibit key.",
                            detail: "Software hysteresis on top of the charge limit."))
        if !inhibit, policy.macOSChargeLimit {
            list.append(FeatureStatus(name: "Top Up", state: helperConnected ? .works : .needsHelper,
                                      detail: "Lifts macOS's Charge Limit to 100% until you unplug or end it, then puts your limit back. Not yet tried on this Mac: the supervised check sets 90%, not 100%."))
        } else {
            list.append(control("Top Up", present: inhibit, allowed: policy.chargeInhibit, missing: "Needs a charge-inhibit key (nothing to lift).",
                                detail: "Lets the battery charge to 100% until unplugged."))
        }
        list.append(control("Heat protection", present: inhibit && temp, allowed: policy.chargeInhibit,
                            missing: temp ? "Temperature is readable, but pausing charging needs a charge-inhibit key." : "Needs a temperature sensor and a charge-inhibit key.",
                            detail: "Pauses charging above the threshold with a 5-minute hold."))
        list.append(control("Stop charging when sleeping", present: inhibit, allowed: policy.chargeInhibit, missing: "Needs a charge-inhibit key.",
                            detail: "Pauses charging just before sleep. Dark-wake behaviour is not guaranteed."))
        if !inhibit, macOSLimit != nil || policy.macOSChargeLimit {
            list.append(FeatureStatus(name: "Keep limit when app is closed", state: .byMacOS,
                                      detail: "macOS's own Charge Limit keeps working after Plateau quits, with nothing to switch on."))
        } else {
            list.append(control("Keep limit when app is closed", present: inhibit, allowed: policy.chargeInhibit, missing: "Needs a charge-inhibit key.",
                                detail: "Helper keeps charging paused after the app quits. Resets on reboot."))
        }
        list.append(control("Discharge / automatic discharge", present: adapter, allowed: policy.adapterControl,
                            missing: "No known adapter-control key (CHIE / CH0I).",
                            detail: "Via \(probe.adapterControl?.rawValue ?? "-"). Adapter is always re-enabled on quit, crash, heartbeat loss and helper start."))
        list.append(control("Calibration", present: adapter, allowed: policy.adapterControl,
                            missing: "Needs the adapter-control key for the discharge phases.",
                            detail: inhibit ? "Full → 10% → full → back to limit."
                                : policy.macOSChargeLimit ? "Full → 10% → full → back to limit. macOS's Charge Limit is lifted to 100% for the run and put back after (not yet tried on this Mac)."
                                : "Full → 10% → full → back to limit. Charge phases need macOS to charge to 100%: turn off macOS's own Charge Limit / Optimized Charging first or the run stalls."))
        list.append(control("MagSafe LED", present: probe.magsafeLED, allowed: policy.magsafeLED,
                            missing: "No ACLC key: no MagSafe LED control on this Mac.",
                            detail: "Values verified by eye with --verify-led."))
        list.append(FeatureStatus(name: "Low Power Mode toggle",
                                  state: !policy.lowPowerMode ? .writeDisabled : (helperConnected ? .works : .needsHelper),
                                  detail: "pmset lowpowermode via the helper. Off unless enabled in the policy; the current state is always shown read-only."))
        list.append(FeatureStatus(name: "Schedule", state: .works,
                                  detail: "Runs while the app runs and the Mac is awake. Actions that need a disabled write are logged as skipped."))
        list.append(FeatureStatus(name: "Power flow", state: .approximate,
                                  detail: probe.systemPowerKey != nil ? "Battery power = voltage × current; system power from read-only SMC \(probe.systemPowerKey!)." : "Battery power = voltage × current; system draw estimated."))
        list.append(FeatureStatus(name: "Hardware battery percentage", state: .works, detail: "Raw remaining ÷ raw full capacity from the battery gauge."))
        list.append(FeatureStatus(name: "Prevent sleep until limit", state: inhibit ? .works : .unsupported,
                                  detail: inhibit ? "IOPM assertion (no root). Can't stop lid-close sleep on battery." : "Only useful with an enforceable limit."))
        list.append(FeatureStatus(name: "Per-component power breakdown (SoC/display/USB)", state: .notImplemented, detail: "Needs private IOReport channels; not attempted."))
        list.append(FeatureStatus(name: "Apps using significant energy", state: .notImplemented, detail: "No public API for per-app energy impact."))
        list.append(FeatureStatus(name: "Shortcuts actions", state: .approximate,
                                  detail: "No App Intents (they need full Xcode). Shortcuts can use Open URL with plateau:// links."))
        list.append(FeatureStatus(name: "Control while asleep / powered off", state: .unsupported,
                                  detail: "On Apple silicon nothing runs while asleep or off."))
        return list
    }
}
