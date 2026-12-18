import Testing

// SwiftPM is unusable with this machine's Command Line Tools, so tests are built as a plain
// executable that hands control to Swift Testing's runner.
@main
struct PlateauTestRunner {
    static func main() async {
        await Testing.__swiftPMEntryPoint() as Never
    }
}
