import Foundation
import Testing

/// Security audit L2: the root log (launchd's stderr file) can't grow without bound.
@Suite("Helper log size cap")
struct LogCapTests {
    func tempFile() -> (String, Int32) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-log-\(UUID().uuidString)").path
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        return (path, fd)
    }

    @Test func aLogOverTheLimitKeepsItsNewestPart() throws {
        let (path, fd) = tempFile()
        defer { close(fd); unlink(path) }
        let line = String(repeating: "x", count: 99) + "\n"
        for i in 0..<300 { _ = "\(i) \(line)".withCString { write(fd, $0, strlen($0)) } }
        LogCap.trim(fd, limit: 10_000, keep: 2_000)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        #expect(text.utf8.count <= 2_200)
        #expect(text.hasPrefix("[plateau-helper] log trimmed"))
        #expect(text.contains("299 x"), "the newest lines stay")
        #expect(!text.contains("\n0 x"), "the oldest go")
        // Writes carry on at the end.
        _ = "after\n".withCString { write(fd, $0, strlen($0)) }
        #expect(try String(contentsOfFile: path, encoding: .utf8).hasSuffix("after\n"))
    }

    @Test func aLogUnderTheLimitIsLeftAlone() throws {
        let (path, fd) = tempFile()
        defer { close(fd); unlink(path) }
        _ = "short\n".withCString { write(fd, $0, strlen($0)) }
        LogCap.trim(fd, limit: 10_000, keep: 2_000)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "short\n")
    }
}
