import Foundation
import Testing

@Suite("About Plateau")
struct AboutPlateauTests {
    @Test func versionLineReadsTheBundle() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "3"]
        #expect(AboutPlateau.versionLine(info: info) == "Plateau 0.2.0 (3)")
    }

    @Test func versionLineWithoutABuildNumber() {
        #expect(AboutPlateau.versionLine(info: ["CFBundleShortVersionString": "0.2.0"]) == "Plateau 0.2.0")
    }

    @Test func versionLineWithoutAVersion() {
        #expect(AboutPlateau.versionLine(info: nil) == "Plateau")
        #expect(AboutPlateau.versionLine(info: ["CFBundleShortVersionString": " "]) == "Plateau")
    }

    @Test func buildsLineNamesTheMaker() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "3"]
        #expect(AboutPlateau.buildsLine(info: info) == "Plateau 0.2.0 (3), made by Kiln.")
    }

    @Test func aboutWindowSaysWhoMadeItAndThatNothingLeavesTheMac() {
        #expect(AboutPlateau.copyright == "Made by Kiln. MIT licence.")
        // The maker is named once, on the copyright line, not again in the credits.
        #expect(AboutPlateau.credits == "Everything runs on your Mac: there's no account, no network access and no analytics.")
        #expect(!AboutPlateau.credits.contains("Kiln"))
    }
}
