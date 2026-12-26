import CryptoKit
import Foundation
import ServiceManagement
import Testing

@Suite("Installing: the login item, the app replaced while open, and words that match")
@MainActor
struct InstallAndRemoveTests {
    /// macOS answers "not found" for an app that was never registered. Taking that as "can't be used"
    /// switched Open at login off for everyone who had never had it on.
    @Test func anAppNeverRegisteredCanBeSwitchedOn() {
        #expect(SystemLoginItem.state(for: .notFound) == .off)
        #expect(SystemLoginItem.state(for: .notRegistered) == .off)
        #expect(SystemLoginItem.state(for: .enabled) == .on)
        #expect(SystemLoginItem.state(for: .requiresApproval) == .needsApproval)
    }

    /// Another version put in this one's place, at the same path: say so before the password, not after.
    @Test func anAppReplacedWhileOpenIsNoticedBeforeThePassword() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-replaced-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for f in OsascriptAdminRunner.requiredFiles { try Data(f.utf8).write(to: folder.appendingPathComponent(f)) }
        let digest = SHA256.hash(data: Data("com.plateau.helper".utf8)).map { String(format: "%02x", $0) }.joined()
        let runner = OsascriptAdminRunner(helperFolder: folder, compiledSHA256: digest)
        #expect(runner.reasonNotToAsk == nil)
        try Data("a newer helper".utf8).write(to: folder.appendingPathComponent("com.plateau.helper"))
        #expect(runner.reasonNotToAsk == "Plateau was moved or replaced while it was open. Quit it and open it again.")
    }

    /// The page says "Installed, but stopped" just above, so the result can't say it wasn't installed.
    @Test func anInstallThatDoesNotStartIsNotCalledNotInstalled() {
        let failed = AdminOutcome.finished(status: 1, output: "Installed, but the helper's socket didn't appear within 10 s.")
        #expect(AppModel.result(of: .install, failed, stoppedNow: true).text
                == "The helper is installed but didn't start. The details below say why.")
        #expect(AppModel.result(of: .install, failed, stoppedNow: false).text
                == "The helper wasn't installed. The details below say why.")
    }
}
