import Foundation

// Colours added app-side. The original tokens live in Core's `Palette`, which is part of the helper's
// build ID; a colour the helper never uses doesn't belong there. ContrastTests compiles this file and
// checks these the same way as the rest.

extension Palette {
    /// Time: History and Schedule, the pages about when things happened or will.
    static let sky = RGB(hex: 0x2F7FC1)

    /// Every token, the app-side ones included, for the contrast checks.
    static var allTokens: [(name: String, color: RGB)] { tokens + [("sky", sky)] }

    /// The hero's state wash: strongest at the top leading corner, fading to `heroWashEnd`. The start
    /// equals `tint`'s alpha, so text on it is covered by the same contrast checks.
    static let heroWashStart = 0.24
    static let heroWashEnd = 0.07

    /// The tint of a button or tile under the pointer: the strongest a tile already has at rest, so its
    /// text is covered by the same contrast checks.
    static let hoverTint = 0.24
    /// A filled button under the pointer: deeper, so its white text reads better, not worse.
    static func strongHover(_ c: RGB) -> RGB { strong(c).blended(0.2, with: .black) }

    /// The popover's own backdrop, opaque. The menu-bar window's glass takes on whatever is behind it,
    /// so over a white page in dark mode it turned pale and the muted text nearly vanished. On this
    /// backdrop every pair ContrastTests checks against `window` holds: it is never lighter than
    /// `window` in dark mode, and equals it in light mode.
    static func popoverBackdrop(dark: Bool) -> RGB { dark ? RGB(hex: 0x262626) : window(dark: false) }
}
