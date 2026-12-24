import Foundation

/// Wire format between the app and the root helper: one JSON request and one JSON response per
/// connection over a Unix-domain socket. The helper only accepts these fixed commands; there is
/// no way to ask it to write an arbitrary SMC key or run an arbitrary command.
public enum HelperIPC {
    public static let label = "com.plateau.helper"
    public static let socketPath = "/var/run/com.plateau.helper.sock"
    /// The socket file's group (admin, gid 80). With mode 0660 the kernel refuses anyone else before
    /// the helper's own per-connection check even runs.
    public static let adminGroup: UInt32 = 80
    public static let installedBinary = "/Library/PrivilegedHelperTools/com.plateau.helper"
    public static let launchDaemonPlist = "/Library/LaunchDaemons/com.plateau.helper.plist"
    /// If the app goes quiet for this long, the helper restores safe defaults.
    public static let heartbeatTimeout: TimeInterval = 90
    /// Both sides check it first, before decoding anything else: the app and the helper are built and
    /// installed separately, so a mismatch must show as "update the helper", not a decode error.
    /// Bump it whenever a request or response changes shape or meaning. 5: the MagSafe light went
    /// (`AppliedState.led`, `confirmLED`). 6 (0.2.0): Low Power Mode through Energy Mode, and the pause key
    /// went (`AppliedState.allowCharging`, `holdOnDisconnect`; the probe's `chargeInhibit`). 7: a limit
    /// change names what it replaces (`macOSLimitOnlyOver`), and every reply says what macOS's preferences
    /// hold (`macOSLimitPrefs`).
    public static let protocolVersion = 7
    /// Hard backstop enforced by the helper itself: never run from battery on the charger below this.
    public static let adapterOffFloorPercent = 5
}

/// What the app asks the hardware to hold: only the charger switch. When the app disappears the helper
/// goes back to `safeDefault` (never leave a Mac draining on its charger).
public struct AppliedState: Codable, Equatable, Sendable {
    public var adapterEnabled: Bool

    public init(adapterEnabled: Bool = true) {
        self.adapterEnabled = adapterEnabled
    }

    public static let safeDefault = AppliedState()
}

/// Which power source an Energy Mode change is for. macOS keeps Energy Mode per source (on this Mac
/// High Power on the charger, Automatic on battery), so a change made for one must not touch the other.
public enum PowerSourceScope: String, Codable, Sendable {
    case battery, charger
}

public struct HelperRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable {
        case status, apply, reset
        /// Set macOS's own Charge Limit to `macOSLimit` (`SystemChargeLimit.settableRange`).
        case setMacOSLimit
        /// Put macOS's Charge Limit back as it was before Plateau first changed it.
        case restoreMacOSLimit
        /// Protocol 3: the latest CPU, GPU and ANE power reading from `powermetrics` (read-only; root only
        /// because powermetrics needs it). Off unless the policy's `powerMetrics` is on.
        case powerSample
        /// Protocol 3: set macOS's Energy Mode (`energyMode`) for one power source (`energyModeSource`,
        /// required) with `pmset -b|-c powermode 0|1|2`. Off unless the policy's `powerMode` is on.
        case setEnergyMode
        /// Protocol 4 (one-password setup): run `setupFeature`'s check now, if the person consented at
        /// install and its conditions hold; stop the running one; report every feature's result;
        /// switch one off (undoing its change first).
        case runCheck, stopCheck, checkStatus, switchOff
    }
    /// The sender's `HelperIPC.protocolVersion` (nil: an app from before the field existed).
    public var protocolVersion: Int?
    public var command: Command
    public var state: AppliedState?
    public var macOSLimit: Int?
    /// With `setMacOSLimit`: write only while the preferences hold exactly this limit, switched on. Every
    /// change Plateau makes for a while (Top up, calibration, a pause) and every put-back names the value
    /// it replaces, so a limit changed elsewhere meanwhile is never overwritten. Nil: write whatever is
    /// there (the person's own choice of a limit).
    public var macOSLimitOnlyOver: Int?
    /// With `setEnergyMode` (protocol 3): the mode, and the one power source it's for.
    public var energyMode: EnergyMode?
    public var energyModeSource: PowerSourceScope?
    /// Protocol 4: with `runCheck` and `switchOff`, the feature.
    public var setupFeature: SetupFeature?
    /// With `stopCheck`: sent as Plateau quits, not by the person pressing Stop, so the check is recorded
    /// as cut short and runs again later. Nil (an older app too): the person's Stop. A helper from before
    /// the field ignores it and records the person's Stop.
    public var appQuitting: Bool?

    public init(command: Command, state: AppliedState? = nil, macOSLimit: Int? = nil, macOSLimitOnlyOver: Int? = nil,
                energyMode: EnergyMode? = nil, energyModeSource: PowerSourceScope? = nil,
                setupFeature: SetupFeature? = nil, appQuitting: Bool? = nil) {
        self.protocolVersion = HelperIPC.protocolVersion
        self.command = command
        self.state = state
        self.macOSLimit = macOSLimit
        self.macOSLimitOnlyOver = macOSLimitOnlyOver
        self.energyMode = energyMode
        self.energyModeSource = energyModeSource
        self.setupFeature = setupFeature
        self.appQuitting = appQuitting
    }
}

/// Power by component, from one `powermetrics` sample (estimates, per its manual page). Each value is
/// nil when the sample didn't have it: the output format hasn't been checked on this Mac yet.
public struct PowerSample: Codable, Equatable, Sendable {
    public var cpuMilliwatts: Double?
    public var gpuMilliwatts: Double?
    public var aneMilliwatts: Double?
    /// CPU + GPU + ANE as powermetrics adds them up, when it reports that.
    public var combinedMilliwatts: Double?
    /// How old the sample was when the helper replied, in seconds.
    public var ageSeconds: Double

    public init(cpuMilliwatts: Double? = nil, gpuMilliwatts: Double? = nil, aneMilliwatts: Double? = nil,
                combinedMilliwatts: Double? = nil, ageSeconds: Double = 0) {
        self.cpuMilliwatts = cpuMilliwatts
        self.gpuMilliwatts = gpuMilliwatts
        self.aneMilliwatts = aneMilliwatts
        self.combinedMilliwatts = combinedMilliwatts
        self.ageSeconds = ageSeconds
    }

    /// True when not one value could be read.
    public var isEmpty: Bool { cpuMilliwatts == nil && gpuMilliwatts == nil && aneMilliwatts == nil && combinedMilliwatts == nil }
}

/// Just the version, decoded before the rest of a request or response so that a message from a
/// different version is recognised as that, whatever else about its shape has changed.
public struct ProtocolEnvelope: Decodable, Sendable {
    public var protocolVersion: Int?
    /// Read as plain text so a command this version doesn't know still decodes.
    public var command: String?

    /// The helper's reply to a request from a different protocol version.
    public static func mismatchMessage(app: Int?, helper: Int) -> String {
        "The app (protocol \(app.map(String.init) ?? "unknown")) and the helper (protocol \(helper)) are from different versions of Plateau. Click Update helper… in Hardware & Safety."
    }
}

public struct HelperResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public var protocolVersion: Int
    public var probe: HardwareProbe?
    public var applied: AppliedState?
    public var policy: WritePolicy?
    public var policyNote: String?
    /// Requested changes the write policy refused.
    public var refused: [String]?
    /// True while Plateau has changed macOS's Charge Limit and not put it back.
    public var macOSLimitChanged: Bool?
    /// A conditional `setMacOSLimit` wasn't made: the preferences didn't hold the value it was to replace.
    public var macOSLimitChangedElsewhere: Bool?
    /// macOS's Charge Limit preferences as they stood when this reply was made. Only the helper can read
    /// them, and they say at once what `pmset -g battlimit` may show minutes later, or not at all on
    /// battery. Nil when they can't be read, and while a setup check runs: they're the check's then.
    public var macOSLimitPrefs: MCLValues?
    /// The helper code it was built from (`BuildInfo.helperSource`: Core, Hardware and Helper).
    public var helperBuild: String?
    /// Protocol 3, with `powerSample`: the latest sample (nil: none yet, or the last run failed).
    public var powerSample: PowerSample?
    /// Protocol 4, with `checkStatus` (and the other setup requests): every feature's check result.
    public var setup: SetupStatus?

    public init(ok: Bool, error: String? = nil, probe: HardwareProbe? = nil, applied: AppliedState? = nil,
                policy: WritePolicy? = nil, policyNote: String? = nil, refused: [String]? = nil,
                macOSLimitChanged: Bool? = nil, macOSLimitChangedElsewhere: Bool? = nil, macOSLimitPrefs: MCLValues? = nil,
                helperBuild: String? = BuildInfo.helperSource, powerSample: PowerSample? = nil, setup: SetupStatus? = nil) {
        self.ok = ok
        self.error = error
        self.protocolVersion = HelperIPC.protocolVersion
        self.probe = probe
        self.applied = applied
        self.policy = policy
        self.policyNote = policyNote
        self.refused = refused
        self.macOSLimitChanged = macOSLimitChanged
        self.macOSLimitChangedElsewhere = macOSLimitChangedElsewhere
        self.macOSLimitPrefs = macOSLimitPrefs
        self.helperBuild = helperBuild
        self.powerSample = powerSample
        self.setup = setup
    }
}

/// What the helper makes of a request's bytes, before anything is handled.
public enum IncomingRequest: Equatable, Sendable {
    case request(HelperRequest)
    /// A `reset` from another protocol version. Honoured: it only moves back to
    /// the Mac's defaults, so an app that no longer matches can still switch the charger back on at once
    /// instead of waiting for the helper's watchdog.
    case resetFromOtherVersion(app: Int?)
    case otherVersion(app: Int?)
    case malformed

    /// A request nests two deep. Far deeper, Foundation's decoder can crash rather than throw, so more
    /// opening brackets than this are refused undecoded.
    static let mostOpenBrackets = 16

    public static func decode(_ data: Data) -> IncomingRequest {
        guard data.count(where: { $0 == UInt8(ascii: "[") || $0 == UInt8(ascii: "{") }) <= mostOpenBrackets else { return .malformed }
        // The version first: a request from another version may not decode at all.
        if let env = try? JSONDecoder().decode(ProtocolEnvelope.self, from: data),
           env.protocolVersion != HelperIPC.protocolVersion {
            return env.command == HelperRequest.Command.reset.rawValue
                ? .resetFromOtherVersion(app: env.protocolVersion) : .otherVersion(app: env.protocolVersion)
        }
        if let req = try? JSONDecoder().decode(HelperRequest.self, from: data) { return .request(req) }
        return .malformed
    }
}
