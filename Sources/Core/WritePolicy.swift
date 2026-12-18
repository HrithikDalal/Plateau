import Foundation

/// Which hardware writes the helper may perform. Everything is OFF by default: key presence or a
/// readable value does not verify what writing it does. A mechanism is enabled only by editing the
/// root-owned policy file after verifying it on the specific Mac (see docs/SAFETY.md).
public struct WritePolicy: Codable, Equatable, Sendable {
    /// Disable the adapter (run from battery while plugged in) via CHIE / CH0I.
    public var adapterControl = false
    /// Pause charging via CHTE / CH0B+CH0C. (Not present on the Mac this was developed on.)
    public var chargeInhibit = false
    /// MagSafe LED via ACLC. Value table unverified.
    public var magsafeLED = false
    /// `pmset -a lowpowermode`. A system setting change; the option is not in this Mac's `pmset` manual
    /// page (macOS 27.3), so it is treated as unverified like the SMC writes.
    public var lowPowerMode = false
    /// Set macOS's own Charge Limit (root's `com.apple.smartcharging.topoffprotection` preferences,
    /// 80–100% only). Not an SMC write, but a system-setting change through undocumented preferences,
    /// so it is off until checked on this Mac with `--verify-macos-limit`.
    public var macOSChargeLimit = false
    /// Free-text record of how/when each mechanism was verified on this Mac.
    public var evidence: [String: String] = [:]

    public init(adapterControl: Bool = false, chargeInhibit: Bool = false, magsafeLED: Bool = false,
                lowPowerMode: Bool = false, macOSChargeLimit: Bool = false, evidence: [String: String] = [:]) {
        self.adapterControl = adapterControl
        self.chargeInhibit = chargeInhibit
        self.magsafeLED = magsafeLED
        self.lowPowerMode = lowPowerMode
        self.macOSChargeLimit = macOSChargeLimit
        self.evidence = evidence
    }

    private enum CodingKeys: String, CodingKey {
        case adapterControl, chargeInhibit, magsafeLED, lowPowerMode, macOSChargeLimit, evidence
    }

    /// Every field is optional in the file and defaults to off, so a policy written for an older
    /// version (without a newer mechanism) still loads, with the newer mechanism disabled.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        adapterControl = try c.decodeIfPresent(Bool.self, forKey: .adapterControl) ?? false
        chargeInhibit = try c.decodeIfPresent(Bool.self, forKey: .chargeInhibit) ?? false
        magsafeLED = try c.decodeIfPresent(Bool.self, forKey: .magsafeLED) ?? false
        lowPowerMode = try c.decodeIfPresent(Bool.self, forKey: .lowPowerMode) ?? false
        macOSChargeLimit = try c.decodeIfPresent(Bool.self, forKey: .macOSChargeLimit) ?? false
        evidence = try c.decodeIfPresent([String: String].self, forKey: .evidence) ?? [:]
    }

    public static let disabled = WritePolicy()
    public static let path = "/Library/Application Support/Plateau/helper-policy.json"
    public static let statePath = "/Library/Application Support/Plateau/helper-state.json"

    public var anyEnabled: Bool { adapterControl || chargeInhibit || magsafeLED || lowPowerMode || macOSChargeLimit }

    /// Decodes a policy file, accepting it only if it is owned by root and not writable by group or
    /// others. Anything else (missing, wrong owner, loose permissions, malformed) → all writes disabled.
    public static func load(data: Data?, ownerUID: UInt32?, mode: UInt16?) -> (WritePolicy, String) {
        guard let data else { return (.disabled, "No policy file: all hardware writes disabled.") }
        guard ownerUID == 0 else { return (.disabled, "Policy file not owned by root: ignored, writes disabled.") }
        guard let mode, mode & 0o022 == 0 else { return (.disabled, "Policy file writable by group/others: ignored, writes disabled.") }
        guard let p = try? JSONDecoder().decode(WritePolicy.self, from: data) else {
            return (.disabled, "Policy file malformed: writes disabled.")
        }
        return (p, p.anyEnabled ? "Policy loaded." : "Policy loaded: all writes disabled.")
    }

    /// Restricts a requested state to what the policy permits. Disallowed changes fall back to the
    /// Mac's normal behaviour (charging allowed, adapter on, LED untouched).
    public func permit(_ requested: AppliedState) -> (AppliedState, [String]) {
        var s = requested
        var refused: [String] = []
        if !s.allowCharging && !chargeInhibit { s.allowCharging = true; refused.append("pause charging (charge-inhibit writes disabled)") }
        if !s.adapterEnabled && !adapterControl { s.adapterEnabled = true; refused.append("disable adapter (adapter-control writes disabled)") }
        if s.led != .system && !magsafeLED { s.led = .system; refused.append("MagSafe LED (LED writes disabled)") }
        return (s, refused)
    }
}
