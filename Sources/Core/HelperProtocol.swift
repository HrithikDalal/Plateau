import Foundation

/// Wire format between the app and the root helper: one JSON request and one JSON response per
/// connection over a Unix-domain socket. The helper only accepts these fixed commands; there is
/// no way to ask it to write an arbitrary SMC key or run an arbitrary command.
public enum HelperIPC {
    public static let label = "com.plateau.helper"
    public static let socketPath = "/var/run/com.plateau.helper.sock"
    public static let installedBinary = "/Library/PrivilegedHelperTools/com.plateau.helper"
    public static let launchDaemonPlist = "/Library/LaunchDaemons/com.plateau.helper.plist"
    /// If the app goes quiet for this long, the helper restores safe defaults.
    public static let heartbeatTimeout: TimeInterval = 90
    public static let protocolVersion = 1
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

    /// What the helper falls back to when the app disappears: the adapter is always re-enabled
    /// (never leave a Mac draining on its charger), and charging stays paused only if the user asked
    /// for "keep limit when app is closed".
    public var afterDisconnect: AppliedState {
        AppliedState(allowCharging: holdOnDisconnect ? allowCharging : true, adapterEnabled: true,
                     led: .system, holdOnDisconnect: holdOnDisconnect)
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
    public var command: Command
    public var state: AppliedState?
    public var lowPowerMode: Bool?
    public var macOSLimit: Int?

    public init(command: Command, state: AppliedState? = nil, lowPowerMode: Bool? = nil, macOSLimit: Int? = nil) {
        self.command = command
        self.state = state
        self.lowPowerMode = lowPowerMode
        self.macOSLimit = macOSLimit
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

    public init(ok: Bool, error: String? = nil, probe: HardwareProbe? = nil, applied: AppliedState? = nil,
                policy: WritePolicy? = nil, policyNote: String? = nil, refused: [String]? = nil,
                macOSLimitChanged: Bool? = nil) {
        self.ok = ok
        self.error = error
        self.protocolVersion = HelperIPC.protocolVersion
        self.probe = probe
        self.applied = applied
        self.policy = policy
        self.policyNote = policyNote
        self.refused = refused
        self.macOSLimitChanged = macOSLimitChanged
    }
}
