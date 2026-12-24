import Foundation

/// A number's minus as U+2212, the typographic minus, not a hyphen (as the menu-bar power reading).
/// A negative zero ("-0.0 W") is written without a sign.
public func signed(_ s: String) -> String {
    guard s.hasPrefix("-") else { return s }
    let rest = String(s.dropFirst())
    let isZero = !rest.contains { $0.isNumber && $0 != "0" }
    return isZero ? rest : "\u{2212}" + rest
}

extension BatterySnapshot {
    /// The battery is taking charge: macOS says so, or current flows into it (the flag can lag the current).
    public var chargingNow: Bool { isCharging || amperageMA > 50 }
}
