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

    /// `sudo rm` of the log while the daemon runs: launchd's descriptor stays open on the removed file,
    /// which nobody can see any more but which still takes disk space. It stays under the cap.
    @Test func aLogRemovedWhileTheDaemonRunsStaysUnderTheLimit() throws {
        let (path, fd) = tempFile()
        defer { close(fd) }
        let log = HelperLog(fd: fd, limit: 20_000, keep: 5_000, checkEvery: 10)
        let filler = String(repeating: "x", count: 60)
        for i in 0..<100 { log.line("before \(i) \(filler)") }
        #expect(unlink(path) == 0)
        for i in 0..<3_000 { log.line("after \(i) \(filler)") }
        var st = stat()
        #expect(fstat(fd, &st) == 0 && st.st_size <= 20_000 + 10 * 100, "\(st.st_size) bytes")
    }

    /// The log removed and another file made at its path while the daemon runs: the trim keeps the
    /// newest part of the daemon's own file and copies nothing from the other one.
    @Test func aTrimKeepsTheDaemonsOwnLinesWhenAnotherFileTakesItsPath() throws {
        let (path, fd) = tempFile()
        let own = open(path, O_RDONLY)                  // only so the test can read the daemon's file afterwards
        defer { close(fd); close(own); unlink(path) }
        let log = HelperLog(fd: fd, limit: 20_000, keep: 5_000, checkEvery: 10)
        let filler = String(repeating: "x", count: 60)
        for i in 0..<400 { log.line("helper \(i) \(filler)") }
        #expect(unlink(path) == 0)
        let other = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        for i in 0..<1_000 { _ = "another file \(i) \(filler)\n".withCString { write(other, $0, strlen($0)) } }
        close(other)
        for i in 400..<420 { log.line("helper \(i) \(filler)") }    // the next size check comes round
        var buf = [UInt8](repeating: 0, count: 100_000)
        let n = pread(own, &buf, buf.count, 0)
        let text = String(decoding: buf[0..<max(0, n)], as: UTF8.self)
        #expect(!text.contains("another file"), "nothing of the other file is copied in")
        #expect(text.hasPrefix("[plateau-helper] log trimmed") && text.contains("helper 399 ") && text.contains("helper 419 "))
        #expect(try String(contentsOfFile: path, encoding: .utf8).hasPrefix("another file 0 "), "the other file is left as it was")
    }

    /// Something at the log's path that isn't a regular file (a named pipe): the trim doesn't wait on it,
    /// and the cap still holds.
    @Test func aTrimDoesntWaitOnSomethingElseAtTheLogsPath() throws {
        let (path, fd) = tempFile()
        defer { close(fd); unlink(path) }
        let line = String(repeating: "x", count: 99) + "\n"
        for i in 0..<300 { _ = "\(i) \(line)".withCString { write(fd, $0, strlen($0)) } }
        #expect(unlink(path) == 0 && mkfifo(path, 0o644) == 0)
        let returned = LockedCount()
        Thread { LogCap.trim(fd, limit: 10_000, keep: 2_000); returned.add() }.start()
        for _ in 0..<50 where returned.value == 0 { Thread.sleep(forTimeInterval: 0.02) }
        let came = returned.value > 0
        if !came {                                      // let a blocked open go, so the thread ends
            let w = open(path, O_WRONLY | O_NONBLOCK)
            Thread.sleep(forTimeInterval: 0.2)
            if w >= 0 { close(w) }
        }
        #expect(came, "the trim was still waiting on the pipe after 1 s")
        var st = stat()
        #expect(fstat(fd, &st) == 0 && st.st_size <= 2_200, "\(st.st_size) bytes")
    }

    @Test func aLogUnderTheLimitIsLeftAlone() throws {
        let (path, fd) = tempFile()
        defer { close(fd); unlink(path) }
        _ = "short\n".withCString { write(fd, $0, strlen($0)) }
        LogCap.trim(fd, limit: 10_000, keep: 2_000)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "short\n")
    }
}
