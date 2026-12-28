import Foundation

/// Where every test puts its files: a folder of its own that `make test` makes and deletes at the end, so
/// a run leaves nothing behind. (Setting TMPDIR isn't enough: Foundation's temporary folder ignores it.) The
/// system's temporary folder when the test program is run directly.
let testTempFolder: URL = ProcessInfo.processInfo.environment["PLATEAU_TEST_TMP"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    ?? FileManager.default.temporaryDirectory
