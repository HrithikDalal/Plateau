import Foundation
import Darwin

/// The two values that make up macOS's Manual Charge Limit, as stored in root's
/// `com.apple.smartcharging.topoffprotection` preferences. Nil means "key absent".
///
/// Source: the open-source `batt` (github.com/charlie0129/batt, pull 166, `pkg/powerui`), which on
/// macOS 27 writes `MCLFeatureState = 1` and `mclLimitValue = <percent>` there and then posts
/// `com.apple.smartcharging.defaultschanged`. Not verified on this Mac until `--verify-macos-limit`
/// passes. The domain also holds battery-learning data: only these two keys are ever touched.
struct MCLValues: Codable, Equatable, Sendable {
    var featureState: Int?
    var limit: Int?

    static let domain = "com.apple.smartcharging.topoffprotection"
    static let featureStateKey = "MCLFeatureState"
    static let limitKey = "mclLimitValue"
    static let changedNotification = "com.apple.smartcharging.defaultschanged"
    /// What Plateau will set: macOS's own range in System Settings. Below 80% reportedly registers too,
    /// but that is unverified, so it is refused.
    static let allowedRange = 80...100
}

/// Reads and writes the two MCL values. Injected so tests never touch real preferences.
protocol MacOSLimitAccess: AnyObject {
    func read() -> MCLValues
    /// Writes both values; nil removes that key (never the domain).
    func write(_ v: MCLValues) throws
    /// Tells macOS's power agent to re-read the preferences.
    func notifyChanged()
}

enum MacOSLimitError: Error, CustomStringConvertible, Equatable {
    case notSaved
    case notConfirmed(MCLValues)

    var description: String {
        switch self {
        case .notSaved: return "macOS didn't save the charge-limit preferences"
        case .notConfirmed(let v): return "The charge-limit preferences read back as state \(v.featureState.map(String.init) ?? "absent"), limit \(v.limit.map(String.init) ?? "absent")"
        }
    }
}

/// The real preferences. Run as root, "current user" is root, so this is root's domain, which is
/// where `batt` writes them (`sudo defaults write com.apple.smartcharging.topoffprotection …`).
final class LiveMacOSLimit: MacOSLimitAccess {
    private let domain = MCLValues.domain as CFString

    func read() -> MCLValues {
        CFPreferencesAppSynchronize(domain)
        func int(_ key: String) -> Int? {
            (CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSNumber)?.intValue
        }
        return MCLValues(featureState: int(MCLValues.featureStateKey), limit: int(MCLValues.limitKey))
    }

    func write(_ v: MCLValues) throws {
        func set(_ key: String, _ value: Int?) {
            CFPreferencesSetValue(key as CFString, value.map { NSNumber(value: $0) }, domain,
                                  kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        set(MCLValues.featureStateKey, v.featureState)
        set(MCLValues.limitKey, v.limit)
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { throw MacOSLimitError.notSaved }
    }

    /// A Darwin notification, the same kind `notify_post` sends (which Swift doesn't import here).
    func notifyChanged() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(MCLValues.changedNotification as CFString), nil, nil, true)
    }
}
