import Foundation
import Testing

// SwiftPM is unusable with this machine's Command Line Tools, so tests are built as a plain
// executable that hands control to Swift Testing's runner.
@main
struct PlateauTestRunner {
    static func main() async {
        // The words the tests expect have a decimal point, whatever this Mac's region uses.
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleLocale"] = "en_US"
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        await Testing.__swiftPMEntryPoint() as Never
    }
}
