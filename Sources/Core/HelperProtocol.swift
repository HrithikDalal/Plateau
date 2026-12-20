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
    public static let protocolVersion = 2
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

    /// `pmset`'s arguments for this change. No scope (an app from before the field existed) means
    /// every source, as before.
    public static func pmsetArguments(lowPowerMode on: Bool, scope: PowerSourceScope?) -> [String] {
        let flag: String
        switch scope {
        case .battery: flag = "-b"
        case .charger: flag = "-c"
        case nil: flag = "-a"
        }
        return [flag, "lowpowermode", on ? "1" : "0"]
    }
}

public struct HelperRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable {
        case status, apply, reset, setLowPowerMode
        /// Set macOS's own Charge Limit to `macOSLimit` (80–100).
        case setMacOSLimit
        /// Put macOS's Charge Limit back as it was before Plateau first changed it.
        case restoreMacOSLimit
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

    public init(command: Command, state: AppliedState? = nil, lowPowerMode: Bool? = nil,
                lowPowerModeSource: PowerSourceScope? = nil, macOSLimit: Int? = nil, onlyIfUnchanged: Bool? = nil) {
        self.protocolVersion = HelperIPC.protocolVersion
        self.command = command
        self.state = state
        self.lowPowerMode = lowPowerMode
        self.lowPowerModeSource = lowPowerModeSource
        self.macOSLimit = macOSLimit
        self.onlyIfUnchanged = onlyIfUnchanged
    }
}

/// Just the version, decoded before the rest of a request or response so that a message from a
/// different version is recognised as that, whatever else about its shape has changed.
public struct ProtocolEnvelope: Decodable, Sendable {
    public var protocolVersion: Int?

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

    public init(ok: Bool, error: String? = nil, probe: HardwareProbe? = nil, applied: AppliedState? = nil,
                policy: WritePolicy? = nil, policyNote: String? = nil, refused: [String]? = nil,
                macOSLimitChanged: Bool? = nil, macOSLimitChangedElsewhere: Bool? = nil,
                helperBuild: String? = BuildInfo.helperSource) {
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
    }
}
