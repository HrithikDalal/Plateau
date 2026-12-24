import Foundation
import Darwin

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
