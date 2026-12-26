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

/// A number with a fixed count of decimals, with the region's decimal mark: "92.0", or "92,0" in Germany.
public func decimal(_ v: Double, _ digits: Int = 1, locale: Locale = .current) -> String {
    String(format: "%.\(digits)f", locale: locale, v)
}

/// "25 min", "2 h", "1 h 10 min": the one way a length of time is written.
func formatDuration(_ minutes: Int) -> String {
    if minutes < 60 { return "\(minutes) min" }
    return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
}
