import Darwin
import Foundation
import Testing

/// A reading that ran out of time must give its pipe back: the app runs for weeks, and each pipe kept
/// open is one file descriptor fewer for the helper's socket.
@Suite(.serialized) struct RuntimeTests {
    /// Pipes this process holds open. Only pipes, so files other tests have open don't count.
    static func openPipes() -> Int {
        (0..<Int32(1024)).filter { fd in
            var st = stat()
            return fstat(fd, &st) == 0 && st.st_mode & S_IFMT == S_IFIFO
        }.count
    }

    @Test func aTopThatTakesTooLongLeavesNoPipeOpen() {
        let before = Self.openPipes()
        let rounds = 12
        for _ in 0..<rounds {
            #expect(EnergyReader.read(timeout: 0.05) == .failed("top took too long"))
        }
        // The stopped `top`s end on their own time; other tests' pipes come and go.
        let deadline = Date().addingTimeInterval(10)
        while Self.openPipes() - before >= rounds / 2, Date() < deadline { usleep(50_000) }
        #expect(Self.openPipes() - before < rounds / 2)
    }

    @Test func aPmsetThatTakesTooLongLeavesNoPipeOpen() {
        let before = Self.openPipes()
        let rounds = 40
        for _ in 0..<rounds { _ = PmsetReport.run(["-g", "battlimit"], timeout: 0) }
        // The stopped `pmset`s end on their own time; other tests' pipes come and go.
        let deadline = Date().addingTimeInterval(10)
        while Self.openPipes() - before >= rounds / 2, Date() < deadline { usleep(50_000) }
        #expect(Self.openPipes() - before < rounds / 2)
    }

    /// A sensor that answers "not a number" gives no reading: saved with the history, it would stop every save.
    @Test(arguments: [Float.nan, .infinity, -.infinity]) func aReadingThatIsNoNumberIsNone(_ v: Float) {
        let bits = v.bitPattern
        #expect(SMC.decodeNumber(type: "flt ", bytes: (0..<4).map { UInt8(truncatingIfNeeded: bits >> (8 * $0)) }) == nil)
    }
}
