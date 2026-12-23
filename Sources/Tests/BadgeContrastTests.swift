import Foundation
import Testing

/// UX audit #8: badges are solid pills with ink text and an ink status mark. They sit on the window
/// (dashboard pages) and on the popover's backdrop, where the token at 14% alone is too dark for dusk
/// and ember ink in dark mode (4.3:1 and 4.4:1). So `Chip` lays an instrument surface under its tint,
/// as `Palette.tint` assumes; this checks the ink on that pill over each place it sits.
@Suite("Contrast: badge text on its pill, wherever the pill sits")
struct BadgeContrastTests {
    /// `Chip`'s tint: `color.opacity(0.14)`, the same alpha as `Palette.tint`.
    static let pillAlpha = 0.14

    /// `Theme.surfaceFill` (the control background at 88%) over `bg`.
    static func surface(over bg: RGB, dark: Bool) -> RGB { (dark ? RGB(hex: 0x1E1E1E) : .white).over(bg, alpha: 0.88) }

    @Test(arguments: [false, true])
    func inkOnThePillOverTheWindowAndThePopover(dark: Bool) {
        for (name, c) in Palette.allTokens {
            let ink = Palette.ink(c, dark: dark)
            for (place, bg) in [("window", Palette.window(dark: dark)), ("popover", Palette.popoverBackdrop(dark: dark))] {
                let pill = c.over(Self.surface(over: bg, dark: dark), alpha: Self.pillAlpha)
                #expect(RGB.contrast(ink, pill) >= 4.5, "\(name) ink on its pill over the \(place), dark \(dark)")
            }
        }
    }

    /// Without the surface under it, the tint alone fails: the reason it's there.
    @Test func theTintAloneOverTheDarkWindowIsTooDarkForDusk() {
        let pill = Palette.dusk.over(Palette.window(dark: true), alpha: Self.pillAlpha)
        #expect(RGB.contrast(Palette.ink(Palette.dusk, dark: true), pill) < 4.5)
    }
}
