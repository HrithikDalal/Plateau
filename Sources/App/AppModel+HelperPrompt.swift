import Foundation

/// The words of the first-launch offer to install the helper, which the app calls the charge
/// controller here. After the one password, the helper checks each feature and switches on the ones that pass.
enum HelperPrompt {
    static let title = "Set up the charge controller"
    static let what = "Plateau can watch your battery on its own. To control charging it installs a small helper that runs as administrator; macOS asks for your password once."
    static let afterwards = "Afterwards Plateau tests each feature on this Mac when it can (for example, it switches the charger off for a minute and back on) and turns on the ones that pass. You'll see each test as it runs, and you can stop it."
    /// "No helper" is the menu-bar window footer's link, kept on one line.
    static let later = "You can do this later in Hardware & Safety, under Helper, or by clicking \"No\u{00A0}helper\" at the bottom of the menu-bar window."
    static let install = "Install helper"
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
        case .running, .stopped, .differentCode:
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
