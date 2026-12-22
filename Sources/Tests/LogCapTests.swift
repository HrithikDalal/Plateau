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

    /// The daemon's queues log at the same moment, and a trim rewrites the file under them. Every line
    /// must come out whole, each writer's lines in its own order, and nothing but lines in the file.
    @Test func linesFromSeveralThreadsStayWholeThroughTrims() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-log-\(UUID().uuidString)").path
        let fd = open(path, O_WRONLY | O_CREAT, 0o644)      // no O_APPEND: a write beside a trim would tear
        defer { close(fd); unlink(path) }
        let log = HelperLog(fd: fd, limit: 20_000, keep: 5_000, checkEvery: 10)
        let filler = String(repeating: "x", count: 40)
        DispatchQueue.concurrentPerform(iterations: 8) { t in
            for i in 0..<500 { log.line("t\(t) line \(i) \(filler)") }
        }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        #expect(text.hasSuffix("\n") && !text.contains("\0"))
        #expect(text.utf8.count <= 20_000 + 10 * 100, "checked every 10 lines")
        var newest: [Int: Int] = [:], whole = 0, trims = 0
        for line in text.split(separator: "\n") {
            if line.hasPrefix("[plateau-helper] log trimmed") { trims += 1; continue }
            let parts = line.split(separator: " ")
            guard parts.count == 5, parts[0] == "[plateau-helper]", parts[2] == "line", parts[4] == filler[...],
                  let t = Int(parts[1].dropFirst()), let i = Int(parts[3]) else {
                Issue.record("not a whole line: \(line.prefix(90))")
                continue
            }
            #expect(i > newest[t] ?? -1, "thread \(t)'s lines are in order")
            newest[t] = i
            whole += 1
        }
        #expect(whole > 50 && trims == 1, "the newest part, under one note that it was trimmed")
    }

    @Test func aLogUnderTheLimitIsLeftAlone() throws {
        let (path, fd) = tempFile()
        defer { close(fd); unlink(path) }
        _ = "short\n".withCString { write(fd, $0, strlen($0)) }
        LogCap.trim(fd, limit: 10_000, keep: 2_000)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "short\n")
    }
}
