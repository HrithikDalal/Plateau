import Foundation

/// The two values that make up macOS's Manual Charge Limit, as stored in root's
/// `com.apple.smartcharging.topoffprotection` preferences. Nil means "key absent".
///
/// Source: the open-source `batt` (github.com/charlie0129/batt, pull 166, `pkg/powerui`), which on
/// macOS 27 writes `MCLFeatureState = 1` and `mclLimitValue = <percent>` there and then posts
/// `com.apple.smartcharging.defaultschanged`. Not verified on this Mac until `--verify-macos-limit`
/// passes. The domain also holds battery-learning data: only these two keys are ever touched.
public struct MCLValues: Codable, Equatable, Sendable {
    public var featureState: Int?
    public var limit: Int?

    public init(featureState: Int?, limit: Int?) { self.featureState = featureState; self.limit = limit }

    /// The limit, while it's on; nil when it's off or was never set.
    public var limitOn: Int? { featureState == 1 ? limit : nil }

    public static let domain = "com.apple.smartcharging.topoffprotection"
    public static let featureStateKey = "MCLFeatureState"
    public static let limitKey = "mclLimitValue"
    public static let changedNotification = "com.apple.smartcharging.defaultschanged"
    /// What Plateau will set. Anything else is refused before a write.
    public static let allowedRange = SystemChargeLimit.settableRange
}
