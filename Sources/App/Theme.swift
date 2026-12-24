import SwiftUI

// Plateau design language ("terrain"). See docs/design-language.md.
//
// 1. One bold element: the plateau gauge. Everything else is quiet and native.
// 2. Solid = active. Dashed = intent that isn't happening (not enforced, possible but switched off).
//    A control that can't act right now has a dashed outline. Status badges never do: they are small
//    solid pills, and one for something that isn't happening leads with a dashed circle.
// 3. Surfaces hold live instruments (readout, gauge, power flow, charts). Settings, values and lists
//    sit flat on the page, divided by hairlines.
// 4. Colour always means a state, never decoration.

enum Theme {
    // MARK: Palette (semantic). The numbers live in `Palette` (AppCore), where ContrastTests checks them.
    /// Brand; holding at the limit; control tint.                        #1F8A84
    static let plateau = color(Palette.plateau)
    /// Charging.                                                          #4E9F5A
    static let meadow = color(Palette.meadow)
    /// Discharging (spending stored energy).                              #C0831F
    static let ochre = color(Palette.ochre)
    /// Heat (too warm, the heat threshold). Nothing else.                  #C8553D
    static let ember = color(Palette.ember)
    /// Calibration; simulation.                                           #6B5FD3
    static let dusk = color(Palette.dusk)
    /// On battery; idle; inactive or not enforced.                        #6E7B88
    static let slate = color(Palette.slate)
    /// Unavailable: this Mac can't do it.                                  #8A7968
    static let stone = color(Palette.stone)
    /// Time: History and Schedule.                                        #2F7FC1
    static let sky = color(Palette.sky)
    /// The gauge's limit handle: the window's control colour, so it reads as a thing to grab in both appearances.
    static let handleFill = Color(nsColor: .controlColor)

    static func color(_ c: RGB) -> Color { Color(.sRGB, red: c.r, green: c.g, blue: c.b) }
    private static func ns(_ c: RGB) -> NSColor { NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1) }
    private static func rgb(_ c: Color) -> RGB {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        return RGB(r: n.redComponent, g: n.greenComponent, b: n.blueComponent)
    }

    /// How an appearance is drawn: dark or light, and whether Increase Contrast is on (macOS gives
    /// those their own appearance names, so dynamic colours follow the setting without any plumbing).
    static func looks(_ appearance: NSAppearance) -> (dark: Bool, increased: Bool) {
        let m = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        return (m == .darkAqua || m == .accessibilityHighContrastDarkAqua,
                m == .accessibilityHighContrastAqua || m == .accessibilityHighContrastDarkAqua)
    }

    private static func dynamic(_ make: @escaping @Sendable (_ dark: Bool, _ increased: Bool) -> NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in let l = looks(appearance); return make(l.dark, l.increased) })
    }

    /// Text and icon version of a palette colour: darker in light mode, lighter in dark mode, so labels
    /// on tinted or translucent backgrounds stay readable (4.5:1 or better: ContrastTests).
    static func ink(_ c: Color) -> Color {
        let base = rgb(c)
        return dynamic { dark, _ in ns(Palette.ink(base, dark: dark)) }
    }

    /// Fill behind white text (primary buttons, the selected segment): 4.5:1 or better for white.
    static func strong(_ c: Color) -> Color { color(Palette.strong(rgb(c))) }
    static func strongHover(_ c: Color) -> Color { color(Palette.strongHover(rgb(c))) }

    /// Secondary text (captions, details, footnotes): 6.5:1 on a surface; darker still with Increase Contrast.
    static let muted = dynamic { dark, increased in ns(Palette.muted(dark: dark, increasedContrast: increased)) }

    /// An outline or line in a token colour at `alpha`; at full strength with Increase Contrast.
    static func line(_ c: Color, _ alpha: Double) -> Color {
        let base = rgb(c)
        return dynamic { _, increased in ns(base).withAlphaComponent(increased ? 1 : alpha) }
    }

    /// The primary text colour at `alpha` (hairlines, tracks, quiet outlines); at least `increasedAlpha`
    /// with Increase Contrast.
    static func primary(_ alpha: Double, increasedAlpha: Double = 0.5) -> Color {
        dynamic { dark, increased in (dark ? NSColor.white : NSColor.black).withAlphaComponent(increased ? max(alpha, increasedAlpha) : alpha) }
    }

    /// Fill for instrument surfaces: close to the window colour, so it reads cleanly over the
    /// translucent menu-bar window whatever the desktop behind it.
    /// The popover's opaque backdrop (Palette.popoverBackdrop): text never depends on what's behind it.
    static let backdrop = dynamic { dark, _ in ns(Palette.popoverBackdrop(dark: dark)) }
    static let surfaceFill = Color(nsColor: .controlBackgroundColor).opacity(0.88)
    static let surfaceStroke = primary(0.08)

    static func color(_ mode: ControlMode) -> Color {
        switch mode {
        case .holding, .full, .pausedByUser: return plateau
        case .charging, .topUp: return meadow
        case .discharging: return ochre
        case .heatPaused: return ember
        case .calibrating: return dusk
        case .onBattery: return slate
        }
    }

    static func symbol(_ mode: ControlMode) -> String {
        switch mode {
        // Not battery glyphs: those draw a fill level, which would disagree with the percentage beside them.
        case .holding, .full: return "equal.circle"
        case .charging, .topUp: return "bolt.fill"
        case .discharging: return "arrow.down.right.circle"
        case .heatPaused: return "thermometer.high"
        case .calibrating: return "dial.medium"
        case .pausedByUser: return "pause.circle"
        case .onBattery: return "bolt.slash"
        }
    }

    static func color(_ state: FeatureState) -> Color {
        switch state {
        case .works, .approximate: return meadow
        // macOS's own setting does it, not Plateau: a plain fact, not "works".
        case .byMacOS: return slate
        case .needsHelper, .writeDisabled: return slate
        case .unsupported: return stone
        }
    }

    /// Display names. Raw values stay unchanged because they're saved and sent to the helper.
    static func title(_ mode: ControlMode) -> String { mode.displayTitle }

    static func title(_ state: FeatureState) -> String { state.displayTitle }

    /// A symbol for states that colour alone shouldn't carry: "Not on this Mac" gets a no-entry sign.
    static func symbol(_ state: FeatureState) -> String? { state == .unsupported ? "nosign" : nil }

    /// Possible but switched off: its badge leads with a dashed circle (`Chip.dashed`).
    static func isDashed(_ state: FeatureState) -> Bool { state == .needsHelper || state == .writeDisabled }

    static let surfaceRadius: CGFloat = 12
    static let controlRadius: CGFloat = 8
}

/// Two voices: SF Pro Rounded for numbers and page titles (the display voice), SF Pro Text for words.
/// One fixed scale.
enum TypeScale {
    static let display = Font.system(size: 56, weight: .semibold, design: .rounded).monospacedDigit()
    static let readout = Font.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit()
    static let value = Font.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit()
    static let smallValue = Font.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit()
    static let title = Font.system(size: 26, weight: .bold, design: .rounded)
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
    /// - Parameter returnAsked: Plateau has asked for it back on, not yet confirmed.
    /// - Parameter macOSLoweringTo: macOS is running the Mac on battery down to this limit (`AppModel.macOSLoweringTo`).
    func physicalDescription(chargerHeldOff: Bool = false, returnAsked: Bool = false, compact: Bool = false,
                             macOSLoweringTo: Int? = nil) -> String {
        if chargerHeldOff && returnAsked { return compact ? "Charger asked back on" : "Charger asked back on, not confirmed yet" }
        if chargerHeldOff { return compact ? "Charger switched off by Plateau" : "Charger switched off by Plateau, running on battery" }
        if !isPluggedIn { return "On battery" }
        if let limit = macOSLoweringTo {
            return MacOSLowering.line(limit: limit, compact: compact)
        }
        if amperageMA < -100 { return "Plugged in, drawing on the battery" }
        if chargingNow { return "Plugged in and charging" }
        return "Plugged in, not charging"
    }

    /// macOS's time to 100% is shown only where the battery is headed there (`toFullMeaningful`):
    /// under a lower limit it would promise a charge that stops early.
    /// With the charger switched off by Plateau, macOS's time to empty is how long the battery would
    /// last at this draw, not how long the discharge has left: said so.
    func timeDescription(toFullMeaningful: Bool, chargerHeldOff: Bool = false) -> String? {
        if let m = minutesToFull, isPluggedIn, toFullMeaningful { return "\(formatDuration(m)) until 100%" }
        if let m = minutesToEmpty, !isPluggedIn {
            return chargerHeldOff ? "Battery lasts \(formatDuration(m)) at this draw" : "\(formatDuration(m)) left"
        }
        return nil
    }
}

func formatDuration(_ minutes: Int) -> String {
    if minutes < 60 { return "\(minutes) min" }
    return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
}

func formatWatts(_ w: Double?) -> String {
    guard let w else { return "–" }
    return signed(String(format: abs(w) < 10 ? "%.1f W" : "%.0f W", w))
}

/// Milliamps, signed like watts: "−693 mA".
func formatMilliamps(_ ma: Int) -> String { signed("\(ma) mA") }


/// The one way a date and time is written in Plateau's text: "Sat 19 Dec, 01:00" (locale order).
func formatDateTime(_ d: Date) -> String {
    d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
}
