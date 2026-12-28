import Foundation

/// The words of the first-launch offer to install the helper. After the one password, the helper checks
/// each feature and switches on the ones that pass (say what it unlocks here, and that
/// the checks then run by themselves).
enum HelperPrompt {
    static let title = "Set up Plateau's helper"
    static let what = "Plateau reads your battery on its own. Its helper lets it change things too: macOS's Charge Limit, Top up, Pause charging, Discharge, Calibration, Heat protection and Energy Mode. It runs as administrator, so macOS asks for your password once."
    static let afterwards = "Then Plateau checks each feature on this Mac by itself and switches on the ones that pass. Your charge limit works right away. A check puts back what it changed (the charger off for up to 2.5 minutes, or macOS's limit raised for up to 15 minutes), and you can stop it."
    /// "No helper" is the menu-bar window footer's link, kept on one line.
    static let later = "Not now? Install it later with Install helper… in the Monitoring only banner, or from \"No\u{00A0}helper\" at the bottom of the menu-bar window."
    static let install = "Install helper…"
    static let skip = "Not now"
}

extension AppModel {
    /// At launch: offers the helper once, to a Mac that doesn't have one. A Mac that already has one
    /// never sees the offer, even if the helper is removed later.
    func offerHelperOnFirstLaunch() {
        guard !helperPromptAnswered else { return }
        switch helperSetup {
        case .unused: return
        case .notInstalled: helperPromptShowing = true
        case .running, .notAdmin, .stopped, .differentCode:
            helperPromptAnswered = true
            save()
        }
    }

    /// "Install helper" runs the Helper section's own Install (the dashboard shows that section);
    /// "Not now" closes the offer. Either way it isn't offered again.
    func answerHelperPrompt(install: Bool) {
        helperPromptShowing = false
        helperPromptAnswered = true
        save()
        if install { performHelperAction(.install) }
    }
}
