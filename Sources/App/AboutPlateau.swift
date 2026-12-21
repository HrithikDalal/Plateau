import AppKit

/// Plateau's About window and the "made by" line. Plateau is made by Kiln: the maker's name appears here,
/// in the README and on the release page, while the app keeps its own icon and colours (see
/// docs/design-language.md: colour always means a state).
enum AboutPlateau {
    static let copyright = "Made by Kiln. MIT licence."
    static let credits = "Plateau is made by Kiln.\nEverything runs on your Mac: there's no account, no network access and no analytics."

    /// "Plateau 0.2.0 (3)" from the bundle's Info.plist values; parts that are missing are left out.
    static func versionLine(info: [String: Any]?) -> String {
        let value = { (key: String) -> String? in
            guard let s = (info?[key] as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
            return s
        }
        guard let version = value("CFBundleShortVersionString") else { return "Plateau" }
        guard let build = value("CFBundleVersion") else { return "Plateau \(version)" }
        return "Plateau \(version) (\(build))"
    }

    /// The line under "Builds" on the Hardware & Safety page.
    static func buildsLine(info: [String: Any]?) -> String {
        "\(versionLine(info: info)), made by Kiln."
    }

    /// Shows the standard About window. Plateau has no Dock icon or app menu, so it's brought to the
    /// front explicitly; otherwise it opens behind the window in use.
    @MainActor static func show() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let text = NSAttributedString(string: credits, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ])
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: text,
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): copyright,
        ])
    }
}
