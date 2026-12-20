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
    static let heroWashStart = 0.14
    static let heroWashEnd = 0.03
}
