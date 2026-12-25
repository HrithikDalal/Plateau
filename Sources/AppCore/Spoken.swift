import Foundation

/// What VoiceOver says for Plateau's values and composite elements. Built here, not in the views, so
/// the wording is tested. Symbols are spoken as words ("80 percent", "9 watts"), never "80%".
public enum Spoken {
    public static func percent(_ p: Int) -> String { "\(p) percent" }

    /// "9 watts", "4.5 watts" (one decimal only when it isn't whole), "1 watt".
    public static func watts(_ w: Double) -> String {
        let a = abs(w)
        let n = (a * 10).rounded() / 10
        let s = n == n.rounded() ? String(Int(n)) : decimal(n)
        return s + (n == 1 ? " watt" : " watts")
    }

    private static let units = ["mA": "milliamp", "V": "volt", "h": "hour", "min": "minute"]

    /// Replaces the units in a display string with words: "92.0%" → "92.0 percent", "1 h 10 min" →
    /// "1 hour 10 minutes".
    public static func words(_ display: String) -> String {
        var s = display.replacingOccurrences(of: "%", with: " percent").replacingOccurrences(of: " °C", with: " degrees Celsius")
        // A signed figure keeps its sign: "−4.2 W" is "minus 4.2 watts" (battery power going out).
        if let r = s.range(of: #"[-\u{2212}]?[0-9.,]+ W\b"#, options: .regularExpression) {
            var number = String(s[r].dropLast(2))
            let negative = number.hasPrefix("-") || number.hasPrefix("\u{2212}")
            if negative { number.removeFirst() }
            if let v = Double(number.replacingOccurrences(of: ",", with: ".")) { s.replaceSubrange(r, with: (negative && v != 0 ? "minus " : "") + watts(v)) }
        }
        while let r = s.range(of: #"[-\u{2212}]?[0-9.,]+ (mA|V|h|min)\b"#, options: .regularExpression) {
            let parts = s[r].split(separator: " ")
            var number = String(parts[0]), sign = ""
            if number.hasPrefix("-") || number.hasPrefix("\u{2212}") { number.removeFirst(); sign = "minus " }
            let unit = units[String(parts[1])] ?? ""
            s.replaceSubrange(r, with: "\(sign)\(number) \(unit)\(number == "1" ? "" : "s")")
        }
        return s.replacingOccurrences(of: "  ", with: " ")
    }

    /// The menu-bar item: "Plateau, 80 percent, Holding at limit", plus "simulated" for pretend data.
    /// `shown`: what stands beside the icon when that isn't the charge ("1 hour 10 minutes left").
    public static func menuBar(percent: Int?, state: String?, shown: String? = nil, simulated: Bool) -> String {
        var parts = ["Plateau"]
        if let percent { parts.append(Self.percent(percent)) }
        if let state { parts.append(state) }
        if let shown { parts.append(shown) }
        if simulated { parts.append("simulated") }
        return parts.joined(separator: ", ")
    }

    /// The big readout and its chip, as one sentence.
    public static func readout(percent: Int, state: String, physical: String, time: String?) -> String {
        ([Self.percent(percent), state, words(physical)] + (time.map { [words($0)] } ?? [])).joined(separator: ". ") + "."
    }

    /// A power-flow node: "Charger, 9 watts", "Battery, giving 4 watts", "Battery, resting".
    public static func powerNode(_ name: String, display: String, batteryWatts: Double? = nil) -> String {
        if let w = batteryWatts, abs(w) > 0.5 {
            return "\(name), \(w > 0 ? "taking" : "giving") \(watts(w))"
        }
        return "\(name), \(words(display).lowercased())"
    }

    /// A statistic with its optional detail: "Maximum capacity, 92.0 percent, Filtered 94.8 percent".
    public static func stat(title: String, value: String, detail: String?) -> String {
        ([title, words(value)] + (detail.map { [words($0)] } ?? [])).joined(separator: ", ")
    }

    /// A chart's summary: "Battery level, last 24 hours: from 64 to 80 percent, lowest 52, highest 80."
    public static func chart(_ name: String, span: String, values: [Double], unit: String) -> String {
        guard let first = values.first, let last = values.last, let lo = values.min(), let hi = values.max() else {
            return "\(name), \(span): no readings yet."
        }
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : decimal(v) }
        return "\(name), \(span): from \(n(first)) to \(n(last)) \(unit), lowest \(n(lo)), highest \(n(hi))."
    }

    /// A step of a sequence: "Step 2 of 4, Discharge to low level, in progress".
    public static func step(_ index: Int, of count: Int, _ title: String, state: String?) -> String {
        (["Step \(index) of \(count)", title] + (state.map { [$0] } ?? [])).joined(separator: ", ")
    }

    /// How to move the limit with the keyboard or VoiceOver; empty when it can't be changed.
    public static func gaugeHint(editable: Bool, range: ClosedRange<Int>) -> String {
        guard editable else { return "" }
        return "Use VoiceOver's increment and decrement, or the left and right arrow keys, to change it from \(range.lowerBound) to \(range.upperBound) percent."
    }
}
