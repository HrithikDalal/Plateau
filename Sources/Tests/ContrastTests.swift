import Foundation
import Testing

/// Every colour pair the app draws, against WCAG: text 4.5:1, graphics (fills, lines, ticks) 3:1.
/// Backgrounds are the worst cases in `Palette` (window grey, and the instrument surface over it).
@Suite("Contrast: every token pair meets WCAG")
struct ContrastTests {
    @Test(arguments: [false, true])
    func textOnSurfacesAndTints(dark: Bool) {
        for (name, c) in Palette.allTokens {
            let ink = Palette.ink(c, dark: dark)
            #expect(RGB.contrast(ink, Palette.surface(dark: dark)) >= 4.5, "\(name) ink on the surface, dark \(dark)")
            #expect(RGB.contrast(ink, Palette.window(dark: dark)) >= 4.5, "\(name) ink on the window, dark \(dark)")
            #expect(RGB.contrast(ink, Palette.tint(c, dark: dark)) >= 4.5, "\(name) ink on its own tint, dark \(dark)")
        }
    }

    @Test func whiteOnEveryStrongFill() {
        for (name, c) in Palette.allTokens { #expect(RGB.contrast(.white, Palette.strong(c)) >= 4.5, "white on \(name)") }
    }

    @Test(arguments: [false, true])
    func fillsAndLinesAreVisibleGraphics(dark: Bool) {
        // Stone is never a fill (only text and outlines of "unavailable").
        for (name, c) in Palette.allTokens where name != "stone" {
            #expect(RGB.contrast(c, Palette.surface(dark: dark)) >= 3.0, "\(name) as a fill, dark \(dark)")
        }
    }

    @Test(arguments: [false, true])
    func mutedTextAndItsIncreasedContrastVersion(dark: Bool) {
        for bg in [Palette.surface(dark: dark), Palette.window(dark: dark)] {
            let normal = RGB.contrast(Palette.muted(dark: dark, increasedContrast: false), bg)
            let high = RGB.contrast(Palette.muted(dark: dark, increasedContrast: true), bg)
            #expect(normal >= 4.5)
            #expect(high >= 7.0 && high > normal)
        }
    }

    /// The popover's backdrop: muted text and every token's ink read on it, and on a surface over it,
    /// whatever is behind the menu-bar window.
    @Test(arguments: [false, true])
    func textOnThePopoverBackdrop(dark: Bool) {
        let back = Palette.popoverBackdrop(dark: dark)
        let surface = (dark ? RGB(hex: 0x1E1E1E) : .white).over(back, alpha: 0.88)
        for bg in [back, surface] {
            #expect(RGB.contrast(Palette.muted(dark: dark, increasedContrast: false), bg) >= 4.5, "muted, dark \(dark)")
            for (name, c) in Palette.allTokens {
                #expect(RGB.contrast(Palette.ink(c, dark: dark), bg) >= 4.5, "\(name) ink, dark \(dark)")
            }
        }
    }

    /// The hero's wash: secondary text sits on the state colour at its strongest wash.
    @Test(arguments: [false, true])
    func mutedTextOnTheHeroWash(dark: Bool) {
        for (name, c) in Palette.allTokens {
            let wash = c.over(Palette.surface(dark: dark), alpha: Palette.heroWashStart)
            #expect(RGB.contrast(Palette.muted(dark: dark, increasedContrast: false), wash) >= 4.5, "muted on the \(name) wash, dark \(dark)")
        }
    }

    /// Under the pointer, buttons and tiles go to the hover tint, and a filled button deepens. The change
    /// has to show, and the text on it still has to read (a tile's caption is muted text).
    @Test(arguments: [false, true])
    func textOnAHoveredControl(dark: Bool) {
        #expect(Palette.hoverTint > 0.14, "a hovered button looks different from one at rest")
        for (name, c) in Palette.allTokens {
            let hovered = c.over(Palette.surface(dark: dark), alpha: Palette.hoverTint)
            #expect(RGB.contrast(Palette.ink(c, dark: dark), hovered) >= 4.5, "\(name) ink, hovered, dark \(dark)")
            #expect(RGB.contrast(Palette.muted(dark: dark, increasedContrast: false), hovered) >= 4.5, "muted on hovered \(name), dark \(dark)")
            #expect(Palette.strongHover(c) != Palette.strong(c))
            #expect(RGB.contrast(.white, Palette.strongHover(c)) >= 4.5, "white on hovered \(name)")
        }
    }

    /// Page icons and action-tile discs: a white symbol on the token at the tile's lightest point.
    @Test func whiteSymbolsOnIconTiles() {
        for (name, c) in Palette.allTokens { #expect(RGB.contrast(.white, c) >= 3.0, "white symbol on \(name)") }
    }

    @Test func theArithmeticMatchesKnownValues() {
        #expect(abs(RGB.contrast(.white, .black) - 21) < 0.01)
        #expect(abs(RGB.contrast(RGB(hex: 0x777777), .white) - 4.48) < 0.01)
        #expect(RGB(hex: 0x1F8A84).blended(0.5, with: .white) == RGB(r: (0x1F / 255.0 + 1) / 2, g: (0x8A / 255.0 + 1) / 2, b: (0x84 / 255.0 + 1) / 2))
    }
}
