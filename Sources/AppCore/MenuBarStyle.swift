import Foundation

/// What the menu-bar item shows next to (or instead of) its icon.
public enum MenuBarStyle: String, Codable, CaseIterable, Sendable {
    case iconAndPercent, percentOnly, iconOnly, iconAndTime, iconAndPower

    public var title: String {
        switch self {
        case .iconAndPercent: return "Icon and charge"
        case .percentOnly: return "Charge only"
        case .iconOnly: return "Icon only"
        case .iconAndTime: return "Icon and time left"
        case .iconAndPower: return "Icon and battery power"
        }
    }

    /// The icon always shows when there is no text, so the item never disappears.
    public func showsIcon(text: String?) -> Bool { self != .percentOnly || text == nil }

    /// The text beside the icon, or nil for none.
    /// Time and power fall back to the charge when the battery doesn't report them.
    /// `toFullMeaningful`: the battery is headed for 100% (no lower limit, or Top up), so macOS's time
    /// to full is worth showing; otherwise the time style shows the charge while plugged in.
    public func text(for s: BatterySnapshot?, toFullMeaningful: Bool = true) -> String? {
        guard let s else { return nil }
        switch self {
        case .iconOnly:
            return nil
        case .iconAndPercent, .percentOnly:
            return "\(s.percent)%"
        case .iconAndTime:
            let minutes = s.isPluggedIn ? (toFullMeaningful ? s.minutesToFull : nil) : s.minutesToEmpty
            guard let m = minutes, m > 0 else { return "\(s.percent)%" }
            return "\(m / 60):" + String(format: "%02d", m % 60)
        case .iconAndPower:
            let watts = Double(s.voltageMV) * Double(s.amperageMA) / 1_000_000
            guard s.voltageMV > 0 else { return "\(s.percent)%" }
            let rounded = Int(watts.rounded())
            if rounded == 0 { return "0 W" }
            // Positive into the battery, negative out of it. U+2212 minus reads better than a hyphen.
            return rounded > 0 ? "+\(rounded) W" : "\u{2212}\(-rounded) W"
        }
    }

    /// The time or power beside the icon, in words; nil when the text is the charge, which is always said.
    public func spoken(for s: BatterySnapshot?, toFullMeaningful: Bool = true) -> String? {
        guard let s, let text = text(for: s, toFullMeaningful: toFullMeaningful), !text.hasSuffix("%") else { return nil }
        guard self == .iconAndTime else { return Spoken.powerNode("battery", display: "resting", batteryWatts: s.batteryPowerW) }
        let m = (s.isPluggedIn ? s.minutesToFull : s.minutesToEmpty) ?? 0
        let time = m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
        return Spoken.words(time) + (s.isPluggedIn ? " until full" : " left")
    }

    /// Settings saved before this option existed only had "show the percentage".
    public static func migrated(showPercent: Bool) -> MenuBarStyle { showPercent ? .iconAndPercent : .iconOnly }
}
