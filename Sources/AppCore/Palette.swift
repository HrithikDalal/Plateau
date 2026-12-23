import Foundation

/// An sRGB colour as numbers, so contrast can be computed and tested without AppKit.
public struct RGB: Equatable, Sendable {
    public var r: Double, g: Double, b: Double

    public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
    public init(hex: UInt32) {
        self.init(r: Double((hex >> 16) & 0xFF) / 255, g: Double((hex >> 8) & 0xFF) / 255, b: Double(hex & 0xFF) / 255)
    }

    public static let white = RGB(hex: 0xFFFFFF)
    public static let black = RGB(hex: 0x000000)

    /// `fraction` of the way towards `other`, per sRGB component (what NSColor's `blended` does).
    public func blended(_ fraction: Double, with other: RGB) -> RGB {
        RGB(r: r + (other.r - r) * fraction, g: g + (other.g - g) * fraction, b: b + (other.b - b) * fraction)
    }

    /// This colour at `alpha`, drawn over `background`.
    public func over(_ background: RGB, alpha: Double) -> RGB { background.blended(alpha, with: self) }

    /// WCAG relative luminance.
    public var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// WCAG contrast ratio, 1 to 21.
    public static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (hi, lo) = a.luminance > b.luminance ? (a.luminance, b.luminance) : (b.luminance, a.luminance)
        return (hi + 0.05) / (lo + 0.05)
    }
}

/// Plateau's palette as numbers (`Theme` turns them into colours). Every pair the app draws is
/// checked against WCAG in `ContrastTests`: text 4.5:1, graphics 3:1.
public enum Palette {
    public static let plateau = RGB(hex: 0x1F8A84)
    public static let meadow = RGB(hex: 0x4E9F5A)
    /// Was #C98A2B: 2.9:1 as a fill on a light surface. This one is 3.2:1 and still reads as ochre.
    public static let ochre = RGB(hex: 0xC0831F)
    public static let ember = RGB(hex: 0xC8553D)
    public static let dusk = RGB(hex: 0x6B5FD3)
    public static let slate = RGB(hex: 0x6E7B88)
    public static let stone = RGB(hex: 0x8A7968)

    public static let tokens: [(name: String, color: RGB)] = [
        ("plateau", plateau), ("meadow", meadow), ("ochre", ochre), ("ember", ember),
        ("dusk", dusk), ("slate", slate), ("stone", stone),
    ]

    /// Text and icon version of a token: darker in light mode, lighter in dark mode.
    public static func ink(_ c: RGB, dark: Bool) -> RGB { dark ? c.blended(0.35, with: .white) : c.blended(0.38, with: .black) }
    /// Fill behind white text.
    public static func strong(_ c: RGB) -> RGB { c.blended(0.3, with: .black) }

    /// Secondary text: captions, details, footnotes. Solid greys, not the system's 3.9:1 one.
    public static func muted(dark: Bool, increasedContrast: Bool) -> RGB {
        switch (dark, increasedContrast) {
        case (false, false): return RGB(hex: 0x5C5C5C)
        case (false, true): return RGB(hex: 0x404040)
        case (true, false): return RGB(hex: 0xA6A6A6)
        case (true, true): return RGB(hex: 0xC8C8C8)
        }
    }

    // Worst-case backgrounds: the window grey, and an instrument surface over it (the control
    // background at 88%). Dark mode uses #333333, lighter than the system window, because the
    // menu-bar window's material can lift it.
    public static func window(dark: Bool) -> RGB { dark ? RGB(hex: 0x333333) : RGB(hex: 0xECECEC) }
    public static func surface(dark: Bool) -> RGB {
        (dark ? RGB(hex: 0x1E1E1E) : .white).over(window(dark: dark), alpha: 0.88)
    }
    /// A token's tint behind its own ink (chips, tiles, warnings), at the strongest alpha used.
    public static func tint(_ c: RGB, dark: Bool) -> RGB { c.over(surface(dark: dark), alpha: 0.14) }
}
