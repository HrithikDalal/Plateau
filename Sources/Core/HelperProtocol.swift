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
    /// installed separately, so a mismatch must show as "reinstall the helper", not a decode error.
    /// Bump it whenever a request or response changes shape or meaning.
    public static let protocolVersion = 4
    /// Hard backstop enforced by the helper itself: never run from battery on the charger below this.
    public static let adapterOffFloorPercent = 5
}

public struct AppliedState: Codable, Equatable, Sendable {
    public var allowCharging: Bool
    public var adapterEnabled: Bool
    public var led: LEDState
    public var holdOnDisconnect: Bool

    public init(allowCharging: Bool = true, adapterEnabled: Bool = true, led: LEDState = .system, holdOnDisconnect: Bool = false) {
        self.allowCharging = allowCharging
        self.adapterEnabled = adapterEnabled
        self.led = led
        self.holdOnDisconnect = holdOnDisconnect
    }

    public static let safeDefault = AppliedState()

    /// The same on the hardware: `holdOnDisconnect` is an instruction for later, not a hardware state.
    public func sameHardware(as other: AppliedState) -> Bool {
        allowCharging == other.allowCharging && adapterEnabled == other.adapterEnabled && led == other.led
    }

    /// What the helper falls back to when the app disappears: the adapter is always re-enabled
    /// (never leave a Mac draining on its charger), and charging stays paused only if the user asked
    /// for "keep limit when app is closed".
    public var afterDisconnect: AppliedState {
        AppliedState(allowCharging: holdOnDisconnect ? allowCharging : true, adapterEnabled: true,
                     led: .system, holdOnDisconnect: holdOnDisconnect)
    }
}

/// Which power source a Low Power Mode change is for. macOS keeps Energy Mode per source (on this Mac
/// High Power on the charger, Automatic on battery), so a change made for one must not touch the other.
public enum PowerSourceScope: String, Codable, Sendable {
    case battery, charger

    /// `pmset`'s arguments for this change: one source, never `-a` (a request without a source is refused).
    public static func pmsetArguments(lowPowerMode on: Bool, scope: PowerSourceScope) -> [String] {
        [scope == .battery ? "-b" : "-c", "lowpowermode", on ? "1" : "0"]
    }
}

public struct HelperRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable {
        case status, apply, reset, setLowPowerMode
        /// Set macOS's own Charge Limit to `macOSLimit` (80–100).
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
        /// switch one off (undoing its change first); answer the MagSafe light question (`ledLooked`).
        case runCheck, stopCheck, checkStatus, switchOff, confirmLED
    }
    /// The sender's `HelperIPC.protocolVersion` (nil: an app from before the field existed).
    public var protocolVersion: Int?
    public var command: Command
    public var state: AppliedState?
    public var lowPowerMode: Bool?
    /// With `setLowPowerMode`: the power source it's for. Optional, so a helper from before the field
    /// ignores it (and changes every source, as it always did).
    public var lowPowerModeSource: PowerSourceScope?
    public var macOSLimit: Int?
    /// With `setMacOSLimit`: write only if the preferences still hold what Plateau last wrote there.
    /// The put-back after Top up or calibration uses it, so a limit changed elsewhere meanwhile wins.
    public var onlyIfUnchanged: Bool?
    /// With `setEnergyMode` (protocol 3): the mode, and the one power source it's for.
    public var energyMode: EnergyMode?
    public var energyModeSource: PowerSourceScope?
    /// Protocol 4: with `runCheck` and `switchOff`, the feature.
    public var setupFeature: SetupFeature?
    /// Protocol 4: with `confirmLED`, whether the light went green, orange, then off.
    public var ledLooked: Bool?

    public init(command: Command, state: AppliedState? = nil, lowPowerMode: Bool? = nil,
                lowPowerModeSource: PowerSourceScope? = nil, macOSLimit: Int? = nil, onlyIfUnchanged: Bool? = nil,
                energyMode: EnergyMode? = nil, energyModeSource: PowerSourceScope? = nil,
                setupFeature: SetupFeature? = nil, ledLooked: Bool? = nil) {
        self.protocolVersion = HelperIPC.protocolVersion
        self.command = command
        self.state = state
        self.lowPowerMode = lowPowerMode
        self.lowPowerModeSource = lowPowerModeSource
        self.macOSLimit = macOSLimit
        self.onlyIfUnchanged = onlyIfUnchanged
        self.energyMode = energyMode
        self.energyModeSource = energyModeSource
        self.setupFeature = setupFeature
        self.ledLooked = ledLooked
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
        "The app (protocol \(app.map(String.init) ?? "unknown")) and the helper (protocol \(helper)) don't match: reinstall the helper from the same build as the app."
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
    /// A conditional `setMacOSLimit` wasn't made: the limit had been changed elsewhere since Plateau set it.
    public var macOSLimitChangedElsewhere: Bool?
    /// The helper code it was built from (`BuildInfo.helperSource`: Core, Hardware and Helper).
    public var helperBuild: String?
    /// Protocol 3, with `powerSample`: the latest sample (nil: none yet, or the last run failed).
    public var powerSample: PowerSample?
    /// Protocol 4, with `checkStatus` (and the other setup requests): every feature's check result.
    public var setup: SetupStatus?

    public init(ok: Bool, error: String? = nil, probe: HardwareProbe? = nil, applied: AppliedState? = nil,
                policy: WritePolicy? = nil, policyNote: String? = nil, refused: [String]? = nil,
                macOSLimitChanged: Bool? = nil, macOSLimitChangedElsewhere: Bool? = nil,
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
        self.helperBuild = helperBuild
        self.powerSample = powerSample
        self.setup = setup
    }
}

/// What the helper makes of a request's bytes, before anything is handled.
public enum IncomingRequest: Equatable, Sendable {
    case request(HelperRequest)
    /// A `reset` from another protocol version (architect r1 minor 3). Honoured: it only moves back to
    /// the Mac's defaults, and without it an app that no longer matches couldn't release a pause the
    /// helper holds for it ("Keep limit when app is closed") until the helper was reinstalled.
    case resetFromOtherVersion(app: Int?)
    case otherVersion(app: Int?)
    case malformed

    public static func decode(_ data: Data) -> IncomingRequest {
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
