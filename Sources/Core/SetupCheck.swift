import Foundation

/// The features the helper checks on this Mac and switches on when they pass, after the one password
/// at install (docs/superpowers/specs/2026-12-22-one-password-setup-design.md). In the order the app
/// asks for them. Low Power Mode needs no check of its own: it is Energy Mode's Low Power (`powerMode`).
public enum SetupFeature: String, Codable, CaseIterable, Sendable {
    case powerMetrics, powerMode, adapterControl, macOSChargeLimit

    /// Goes up when a check's pass rule changes: a pass from an older version no longer counts, and the
    /// check runs again by itself (no password). Energy Mode is at 2: since Low Power Mode is switched as Energy Mode's
    /// Low Power, its check always writes Low Power (version 1 did only by circumstance).
    public var checkVersion: Int {
        switch self {
        case .powerMode: return 2
        case .powerMetrics, .adapterControl, .macOSChargeLimit: return 1
        }
    }

    /// The no-limit form of the macOS limit check may run by itself only once it has passed a supervised
    /// run.
    public static let noLimitFormApproved = false
}

public enum CheckResultKind: String, Codable, Sendable {
    case passed, failed, refused, stopped
    /// The check is over, and macOS hasn't yet taken its original limit back; the helper keeps at it.
    case restoring
}

/// What one check came to, kept in `checks/<feature>.json` (root-owned) and shown by the app.
public struct CheckRecord: Codable, Equatable, Sendable {
    public var feature: SetupFeature
    public var result: CheckResultKind
    /// Why, in words, for anything but a pass.
    public var detail: String?
    /// `MachineIdentity.stamp` when it ran.
    public var stamp: String
    public var checkVersion: Int
    public var helperSource: String
    public var finishedAt: Date
    public var lines: [String]
    /// The person switched the feature off afterwards; it isn't checked again until they ask.
    public var switchedOffByYou: Bool

    public init(feature: SetupFeature, result: CheckResultKind, detail: String? = nil, stamp: String, checkVersion: Int,
                helperSource: String, finishedAt: Date, lines: [String] = [], switchedOffByYou: Bool = false) {
        self.feature = feature
        self.result = result
        self.detail = detail
        self.stamp = stamp
        self.checkVersion = checkVersion
        self.helperSource = helperSource
        self.finishedAt = finishedAt
        self.lines = lines
        self.switchedOffByYou = switchedOffByYou
    }

    /// The detail of a check the person stopped from Plateau: not started again on its own.
    public static let stoppedByYou = "stopped from Plateau"
    /// The detail of a check Plateau stopped as it quit: started again on its own, like one stopped by sleep.
    public static let stoppedByQuitting = "Plateau quit"

    /// The detail of a pass that came from ordinary use, not from a run of the check (`WritePolicy.Trial`).
    public static let confirmedInUse = "confirmed in use"
    /// The detail of a limit on trial that macOS didn't keep: off, and its check runs by itself.
    public static let limitNotKept = "macOS didn't keep the limit"

    /// A pass on this Mac and macOS build, by the current version of the check.
    public func stillCounts(stamp: String) -> Bool {
        result == .passed && self.stamp == stamp && checkVersion == feature.checkVersion
    }
}

/// The features the person agreed, at install, to have checked and switched on. Written by root
/// (`install-helper.sh --consent`); the helper runs no check without it.
public struct SetupConsent: Codable, Equatable, Sendable {
    public var features: [SetupFeature]

    public static let path = "/Library/Application Support/Plateau/setup-consent.json"

    public init(features: [SetupFeature]) { self.features = features }

    private enum CodingKeys: String, CodingKey { case features }

    /// Names this version doesn't know (or that are never checked) are dropped, not an error.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let names = try c.decodeIfPresent([String].self, forKey: .features) ?? []
        features = names.compactMap(SetupFeature.init(rawValue:))
    }
}

public struct RunningCheck: Codable, Equatable, Sendable {
    public var feature: SetupFeature
    public var startedAt: Date
    public var lines: [String]

    public init(feature: SetupFeature, startedAt: Date, lines: [String] = []) {
        self.feature = feature
        self.startedAt = startedAt
        self.lines = lines
    }
}

public struct SetupFeatureState: Codable, Equatable, Sendable {
    public var feature: SetupFeature
    public var consented: Bool
    public var record: CheckRecord?

    public init(feature: SetupFeature, consented: Bool, record: CheckRecord? = nil) {
        self.feature = feature
        self.consented = consented
        self.record = record
    }
}

/// The helper's answer to `checkStatus`.
public struct SetupStatus: Codable, Equatable, Sendable {
    public var running: RunningCheck?
    public var features: [SetupFeatureState]

    public init(running: RunningCheck? = nil, features: [SetupFeatureState] = []) {
        self.running = running
        self.features = features
    }

    public func state(_ f: SetupFeature) -> SetupFeatureState? { features.first { $0.feature == f } }
}
