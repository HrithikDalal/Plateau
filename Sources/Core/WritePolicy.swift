import Foundation

/// Which hardware writes the helper may perform. Everything is OFF by default: key presence or a
/// readable value does not verify what writing it does. A mechanism is enabled only in the root-owned
/// policy file, which the helper writes when the mechanism's check passes on this Mac (with the
/// person's consent at install). The file alone decides: each switch counts only with this Mac's stamp
/// (`verifiedOn`) and the current version of its check (`checkVersions`). See docs/SAFETY.md §2a.
/// One exception: macOS's Charge Limit may be on before its check has passed, on trial (`trial`).
public struct WritePolicy: Codable, Equatable, Sendable {
    /// Disable the adapter (run from battery while plugged in) via CHIE.
    public var adapterControl = false
    /// Set macOS's own Charge Limit (root's `com.apple.smartcharging.topoffprotection` preferences,
    /// 50–100% only). Not an SMC write, but a system-setting change through undocumented preferences,
    /// so it is off until checked on this Mac with `--verify-macos-limit`.
    public var macOSChargeLimit = false
    /// Run `/usr/bin/powermetrics` (fixed arguments, at most once every 10 s) for power by component.
    /// Read-only, but a new root process and an output format not yet checked on this Mac, so it is off
    /// until its setup check passes. Absent in older files: off.
    public var powerMetrics = false
    /// `pmset -b|-c powermode 0|1|2` (Energy Mode for one power source: Automatic, Low Power, High
    /// Power). A system setting change through an option this Mac's `pmset` manual page doesn't list,
    /// so it is unverified and off until checked. Absent in older files: off. Low Power Mode is
    /// Energy Mode's Low Power (`powermode 1`), so it goes through this switch too.
    public var powerMode = false
    /// Free-text record of how/when each mechanism was verified on this Mac.
    public var evidence: [String: String] = [:]
    /// For each enabled mechanism, the Mac and macOS build it was checked on (`MachineIdentity.stamp`).
    /// A mechanism whose stamp is missing or names another model or build is loaded as disabled.
    public var verifiedOn: [String: String] = [:]
    /// For each mechanism a setup check switched on, the version of that check that passed
    /// (`SetupFeature.checkVersion`). A mechanism with a setup check is loaded as disabled unless this is
    /// the check's current version, so a pass from a check that has since changed doesn't count. A missing
    /// entry means 1: every file from before this key was written by version 1 of each check.
    public var checkVersions: [String: Int] = [:]

    /// A mechanism that is on before its check has passed on this Mac and macOS build, while the helper
    /// confirms it in ordinary use (`LimitTrialWatch`): after an install, and after a macOS update.
    public struct Trial: Codable, Equatable, Sendable {
        /// The Mac and macOS build it's on trial on: on any other it doesn't count.
        public var stamp: String
        /// Seconds since 1970.
        public var since: TimeInterval
        /// Its check passed on an earlier macOS build of this Mac: a macOS update, not a first setup.
        public var passedBefore: Bool
        public init(stamp: String, since: TimeInterval, passedBefore: Bool) {
            self.stamp = stamp; self.since = since; self.passedBefore = passedBefore
        }
        /// How long ordinary use gets to confirm it before Plateau runs the check itself.
        public static let days = 15
        public func isOverdue(at now: Date) -> Bool { now.timeIntervalSince1970 - since >= Double(Self.days) * 86_400 }
    }
    public var trial: [String: Trial] = [:]
    /// The only mechanism that may be on trial: a setting of macOS's own. The charger switch writes to the
    /// hardware, and the other two are checked within seconds.
    public static let trialMechanisms: Set<String> = ["macOSChargeLimit"]

    private func onTrial(_ name: String, stamp: String) -> Bool {
        Self.trialMechanisms.contains(name) && trial[name]?.stamp == stamp
    }

    public init(adapterControl: Bool = false,
                macOSChargeLimit: Bool = false, powerMetrics: Bool = false,
                powerMode: Bool = false, evidence: [String: String] = [:], verifiedOn: [String: String] = [:],
                checkVersions: [String: Int] = [:], trial: [String: Trial] = [:]) {
        self.adapterControl = adapterControl
        self.macOSChargeLimit = macOSChargeLimit
        self.powerMetrics = powerMetrics
        self.powerMode = powerMode
        self.evidence = evidence
        self.verifiedOn = verifiedOn
        self.checkVersions = checkVersions
        self.trial = trial
    }

    /// A file may still hold `magsafeLED` (from before the MagSafe light was removed), `lowPowerMode`
    /// (from before Low Power Mode went through Energy Mode, protocol 6) or `chargeInhibit` (from before
    /// the pause key went, protocol 6): they're ignored, and every other key keeps its meaning.
    private enum CodingKeys: String, CodingKey {
        case adapterControl, macOSChargeLimit, powerMetrics, powerMode, evidence, verifiedOn, checkVersions, trial
    }

    /// The switches from before protocol 3 are always written (but `chargeInhibit`, gone: an older build
    /// reads it as off); a newer one only when it's on, so an older build reads a policy the same.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(adapterControl, forKey: .adapterControl)
        try c.encode(macOSChargeLimit, forKey: .macOSChargeLimit)
        if powerMetrics { try c.encode(powerMetrics, forKey: .powerMetrics) }
        if powerMode { try c.encode(powerMode, forKey: .powerMode) }
        try c.encode(evidence, forKey: .evidence)
        try c.encode(verifiedOn, forKey: .verifiedOn)
        if !checkVersions.isEmpty { try c.encode(checkVersions, forKey: .checkVersions) }
        if !trial.isEmpty { try c.encode(trial, forKey: .trial) }
    }

    /// Every field is optional in the file and defaults to off, so a policy written for an older
    /// version (without a newer mechanism) still loads, with the newer mechanism disabled.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        adapterControl = try c.decodeIfPresent(Bool.self, forKey: .adapterControl) ?? false
        macOSChargeLimit = try c.decodeIfPresent(Bool.self, forKey: .macOSChargeLimit) ?? false
        powerMetrics = try c.decodeIfPresent(Bool.self, forKey: .powerMetrics) ?? false
        powerMode = try c.decodeIfPresent(Bool.self, forKey: .powerMode) ?? false
        evidence = try c.decodeIfPresent([String: String].self, forKey: .evidence) ?? [:]
        verifiedOn = try c.decodeIfPresent([String: String].self, forKey: .verifiedOn) ?? [:]
        checkVersions = try c.decodeIfPresent([String: Int].self, forKey: .checkVersions) ?? [:]
        trial = try c.decodeIfPresent([String: Trial].self, forKey: .trial) ?? [:]
    }

    /// The mechanism names as they appear in the file.
    public static let mechanismNames = ["adapterControl", "macOSChargeLimit", "powerMetrics", "powerMode"]

    private func isEnabled(_ name: String) -> Bool {
        switch name {
        case "adapterControl": return adapterControl
        case "macOSChargeLimit": return macOSChargeLimit
        case "powerMetrics": return powerMetrics
        case "powerMode": return powerMode
        default: return false
        }
    }

    /// Sets one mechanism by its name in the file; unknown names are ignored.
    public mutating func setEnabled(_ name: String, _ on: Bool) {
        switch name {
        case "adapterControl": adapterControl = on
        case "macOSChargeLimit": macOSChargeLimit = on
        case "powerMetrics": powerMetrics = on
        case "powerMode": powerMode = on
        default: break
        }
    }

    /// Turns off every enabled mechanism neither stamped as checked on `identity` nor on trial there.
    /// Returns their names.
    public mutating func restrict(to identity: MachineIdentity) -> [String] {
        let stale = Self.mechanismNames.filter { isEnabled($0) && verifiedOn[$0] != identity.stamp && !onTrial($0, stamp: identity.stamp) }
        for name in stale { setEnabled(name, false) }
        return stale
    }

    /// Turns off every enabled mechanism whose setup check isn't at the version that passed
    /// (`checkVersions`; a missing entry means 1). Returns their names.
    public mutating func restrictToCurrentChecks() -> [String] {
        let changed = SetupFeature.allCases
            .filter { isEnabled($0.rawValue) && (checkVersions[$0.rawValue] ?? 1) != $0.checkVersion }
            .map(\.rawValue)
        for name in changed { setEnabled(name, false) }
        return changed
    }

    public static let disabled = WritePolicy()
    public static let path = "/Library/Application Support/Plateau/helper-policy.json"
    public static let statePath = "/Library/Application Support/Plateau/helper-state.json"

    public var anyEnabled: Bool { adapterControl || macOSChargeLimit || powerMetrics || powerMode }

    /// Decodes a policy file, accepting it only if it is owned by root and not writable by group or
    /// others. Anything else (missing, wrong owner, loose permissions, malformed) → all writes disabled.
    /// A mechanism checked on another Mac model or macOS build (or with no stamp), or by another version
    /// of its check, is loaded as disabled.
    public static func load(data: Data?, ownerUID: UInt32?, mode: UInt16?, identity: MachineIdentity) -> (WritePolicy, String) {
        guard let data else { return (.disabled, "No policy file: nothing is switched on.") }
        guard ownerUID == 0 else { return (.disabled, "Policy file not owned by root: ignored, writes disabled.") }
        guard let mode, mode & 0o022 == 0 else { return (.disabled, "Policy file writable by group/others: ignored, writes disabled.") }
        guard var p = try? JSONDecoder().decode(WritePolicy.self, from: data) else {
            return (.disabled, "Policy file malformed: writes disabled.")
        }
        let stale = p.restrict(to: identity)
        let changed = p.restrictToCurrentChecks()
        var note = p.anyEnabled ? "Policy loaded." : "Policy loaded: all writes disabled."
        if !stale.isEmpty {
            note += " Not checked on this Mac and macOS build (\(identity.stamp)), so disabled until checked again: \(stale.joined(separator: ", "))."
        }
        let trying = mechanismNames.filter { p.isEnabled($0) && p.verifiedOn[$0] != identity.stamp }
        if !trying.isEmpty {
            note += " On before its check has passed here, while the helper confirms it in use: \(trying.joined(separator: ", "))."
        }
        if !changed.isEmpty {
            note += " Its check has changed since it passed, so disabled until the new check passes: \(changed.joined(separator: ", "))."
        }
        return (p, note)
    }

    /// Restricts a requested state to what the policy permits. Disallowed changes fall back to the
    /// Mac's normal behaviour (adapter on).
    public func permit(_ requested: AppliedState) -> (AppliedState, [String]) {
        var s = requested
        var refused: [String] = []
        if !s.adapterEnabled && !adapterControl { s.adapterEnabled = true; refused.append("disable adapter (adapter-control writes disabled)") }
        return (s, refused)
    }
}
