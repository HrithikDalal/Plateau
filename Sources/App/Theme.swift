import SwiftUI

// Plateau design language ("terrain"). See docs/design-language.md.
//
// 1. One bold element: the plateau gauge. Everything else is quiet and native.
// 2. Solid = active. Dashed = intent that isn't happening (not enforced, possible but switched off).
// 3. Surfaces hold live instruments (readout, gauge, power flow, charts). Settings, values and lists
//    sit flat on the page, divided by hairlines.
// 4. Colour always means a state, never decoration.

enum Theme {
    // MARK: Palette (semantic)
    /// Brand; holding at the limit; sailing; control tint.               #1F8A84
    static let plateau = Color(red: 0.122, green: 0.541, blue: 0.518)
    /// Charging.                                                          #4E9F5A
    static let meadow = Color(red: 0.306, green: 0.624, blue: 0.353)
    /// Discharging (spending stored energy).                              #C98A2B
    static let ochre = Color(red: 0.788, green: 0.541, blue: 0.169)
    /// Heat (too warm, the heat threshold). Nothing else.                  #C8553D
    static let ember = Color(red: 0.784, green: 0.333, blue: 0.239)
    /// Calibration; simulation.                                           #6B5FD3
    static let dusk = Color(red: 0.420, green: 0.373, blue: 0.827)
    /// On battery; idle; inactive or not enforced.                        #6E7B88
    static let slate = Color(red: 0.431, green: 0.482, blue: 0.533)
    /// Unavailable: Plateau has no verified way to do it on this Mac.     #8A7968
    static let stone = Color(red: 0.541, green: 0.475, blue: 0.408)

    /// Text and icon version of a palette colour: darker in light mode, lighter in dark mode, so labels
    /// on tinted or translucent backgrounds stay readable (about 4.5:1 or better on white/near-black).
    static func ink(_ c: Color) -> Color {
        let base = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        return Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return (dark ? base.blended(withFraction: 0.35, of: .white) : base.blended(withFraction: 0.38, of: .black)) ?? base
        })
    }

    /// Fill behind white text (primary buttons, the selected segment): the palette colour darkened in
    /// both appearances, so white text keeps at least 4.5:1 (5.4:1 or better for every token).
    static func strong(_ c: Color) -> Color {
        let base = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        return Color(nsColor: base.blended(withFraction: 0.3, of: .black) ?? base)
    }

    /// Fill for instrument surfaces: close to the window colour, so it reads cleanly over the
    /// translucent menu-bar window whatever the desktop behind it.
    static let surfaceFill = Color(nsColor: .controlBackgroundColor).opacity(0.88)
    static let surfaceStroke = Color.primary.opacity(0.08)

    static func color(_ mode: ControlMode) -> Color {
        switch mode {
        case .holding, .sailing, .full, .sleepPaused, .pausedByUser: return plateau
        case .charging, .topUp: return meadow
        case .discharging: return ochre
        case .heatPaused: return ember
        case .calibrating: return dusk
        case .onBattery: return slate
        }
    }

    static func symbol(_ mode: ControlMode) -> String {
        switch mode {
        case .holding, .full: return "battery.100percent.bolt"
        case .sailing: return "sailboat"
        case .charging, .topUp: return "bolt.fill"
        case .discharging: return "arrow.down.right.circle"
        case .heatPaused: return "thermometer.high"
        case .calibrating: return "dial.medium"
        case .sleepPaused, .pausedByUser: return "pause.circle"
        case .onBattery: return "battery.75percent"
        }
    }

    static func color(_ state: FeatureState) -> Color {
        switch state {
        case .works: return meadow
        case .approximate, .byMacOS: return meadow
        case .needsHelper, .writeDisabled, .notImplemented: return slate
        case .unsupported: return stone
        }
    }

    /// Display names. Raw values stay unchanged because they're saved and sent to the helper.
    static func title(_ mode: ControlMode) -> String {
        mode == .heatPaused ? "Too warm, paused" : mode.rawValue
    }

    static func title(_ state: FeatureState) -> String { state.displayTitle }

    /// A symbol for states that colour alone shouldn't carry: "no verified way here" gets a no-entry sign.
    static func symbol(_ state: FeatureState) -> String? { state == .unsupported ? "nosign" : nil }

    /// Possible but switched off → drawn dashed.
    static func isDashed(_ state: FeatureState) -> Bool { state == .needsHelper || state == .writeDisabled }

    static let surfaceRadius: CGFloat = 12
    static let controlRadius: CGFloat = 8
}

/// Two voices: SF Pro Rounded for numbers, SF Pro Text for words. One fixed scale.
enum TypeScale {
    static let display = Font.system(size: 56, weight: .semibold, design: .rounded).monospacedDigit()
    static let readout = Font.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit()
    static let value = Font.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit()
    static let smallValue = Font.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit()
    static let title = Font.system(size: 22, weight: .bold)
    static let heading = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 13)
    /// Text on controls: chips, buttons, tiles.
    static let label = Font.system(size: 11, weight: .semibold)
    static let button = Font.system(size: 12, weight: .semibold)
    static let caption = Font.system(size: 12)
    static let footnote = Font.system(size: 11)
    static let code = Font.system(size: 11, design: .monospaced)
}

enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

// MARK: - Plain-language state (what the battery is actually doing)

extension BatterySnapshot {
    /// - Parameter chargerHeldOff: Plateau has the charger switched off, so macOS may call it unplugged.
    func physicalDescription(chargerHeldOff: Bool = false, compact: Bool = false) -> String {
        if chargerHeldOff { return compact ? "Charger switched off by Plateau" : "Charger switched off by Plateau, running on battery" }
        if !isPluggedIn { return "On battery" }
        if amperageMA < -100 { return "Plugged in, drawing on the battery" }
        if isCharging || amperageMA > 50 { return "Plugged in and charging" }
        return "Plugged in, not charging"
    }

    var timeDescription: String? {
        if let m = minutesToFull, isPluggedIn { return "\(formatDuration(m)) until full" }
        if let m = minutesToEmpty, !isPluggedIn { return "\(formatDuration(m)) left" }
        return nil
    }
}

func formatDuration(_ minutes: Int) -> String {
    if minutes < 60 { return "\(minutes) min" }
    return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
}

func formatWatts(_ w: Double?) -> String {
    guard let w else { return "–" }
    return String(format: abs(w) < 10 ? "%.1f W" : "%.0f W", w)
}

/// The one way a date and time is written in Plateau's text: "Sat 19 Dec, 01:00" (locale order).
func formatDateTime(_ d: Date) -> String {
    d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
}
