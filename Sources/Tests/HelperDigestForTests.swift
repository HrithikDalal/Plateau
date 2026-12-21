// The app gets BuildInfo.helperSHA256 from build/HelperDigest.swift (made by make); tests use this
// fixed value so they don't depend on building the helper.
extension BuildInfo {
    static let helperSHA256 = String(repeating: "a", count: 64)
}
