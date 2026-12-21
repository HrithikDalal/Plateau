import CryptoKit
import Foundation
import Testing

@Suite("Admin prompt: the command run as root, and what comes back")
struct AdminPromptTests {
    let sha = String(repeating: "ab", count: 32)

    @Test func shellQuotingSurvivesSpacesAndQuotes() {
        #expect(AdminScript.shellQuoted("/Volumes/My Disk/it's \"x\"\\y/Plateau.app")
                == #"'/Volumes/My Disk/it'\''s "x"\y/Plateau.app'"#)
    }

    @Test func sourceIsOneFixedCommand() {
        let source = AdminScript.source(scriptPath: #"/A "B"/plateau-admin.sh"#,
                                        request: AdminRequest(arguments: ["install", sha], prompt: "anything"))
        #expect(source == #"do shell script "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root /bin/zsh -f '/A \"B\"/plateau-admin.sh' 'install' '"#
                + sha + #"'" with administrator privileges without altering line endings"#)
        #expect(!source.contains("anything"), "macOS ignores the prompt text; the app shows it instead")
    }

    @Test func sourceEscapesBackslashesForAppleScript() {
        let source = AdminScript.source(scriptPath: #"/A\B/plateau-admin.sh"#,
                                        request: AdminRequest(arguments: ["start"], prompt: ""))
        #expect(source.contains(#"'/A\\B/plateau-admin.sh' 'start'"#))
    }

    /// osascript itself runs with only a system PATH: `do shell script` hands its environment to the
    /// root /bin/sh, which reads variables such as SHELLOPTS and PS4 before `env -i` runs (review).
    @MainActor @Test func osascriptRunsWithASystemPathOnly() {
        let process = OsascriptAdminRunner.makeProcess(source: "return 1")
        #expect(process.environment == ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
        #expect(process.executableURL?.path == "/usr/bin/osascript")
        #expect(process.arguments == ["-e", "return 1"])
    }

    @Test func parseFinished() {
        #expect(AdminOutcome.parse(osascriptStatus: 0, stdout: "line one\nline two\nplateau-admin-exit: 3\n", stderr: "")
                == .finished(status: 3, output: "line one\nline two"))
        #expect(AdminOutcome.parse(osascriptStatus: 0, stdout: "plateau-admin-exit: 0", stderr: "")
                == .finished(status: 0, output: ""))
    }

    @Test func parseCancelled() {
        // As seen on macOS 27.3, and the same error in another language: only the number counts.
        #expect(AdminOutcome.parse(osascriptStatus: 1, stdout: "",
                                   stderr: "0:196: execution error: User cancelled. (-128)\n") == .cancelled)
        #expect(AdminOutcome.parse(osascriptStatus: 1, stdout: "",
                                   stderr: "0:120: execution error: Benutzer hat abgebrochen. (-128)") == .cancelled)
    }

    @Test func parseMissingExitLine() {
        guard case .couldNotRun(let why) = AdminOutcome.parse(osascriptStatus: 0, stdout: "half\n", stderr: "") else {
            Issue.record("expected couldNotRun"); return
        }
        #expect(why.contains("didn't finish"))
    }

    @Test func parseOtherError() {
        #expect(AdminOutcome.parse(osascriptStatus: 1, stdout: "", stderr: "0:196: execution error: err\n (3)\n")
                == .couldNotRun("0:196: execution error: err\n (3)"))
        // An exit line in a failed run doesn't count: the script itself never exits non-zero.
        #expect(AdminOutcome.parse(osascriptStatus: 1, stdout: "plateau-admin-exit: 0", stderr: "boom")
                == .couldNotRun("boom"))
    }

    // MARK: Whether this copy of Plateau carries a usable helper

    static let files = ["com.plateau.helper", "com.plateau.helper.plist", "install-helper.sh",
                        "uninstall-helper.sh", "plateau-admin.sh"]

    /// A complete Helper folder in a temporary place; returns it and the helper's SHA-256.
    func helperFolder(leavingOut missing: String? = nil) throws -> (URL, String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-admin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for f in Self.files where f != missing {
            try Data("contents of \(f)".utf8).write(to: dir.appendingPathComponent(f))
        }
        let digest = SHA256.hash(data: Data("contents of com.plateau.helper".utf8)).map { String(format: "%02x", $0) }.joined()
        return (dir, digest)
    }

    @MainActor @Test func runnerUnavailableReasons() throws {
        let notCarried = "This copy of Plateau doesn't carry its helper. Use the app from the release zip or from make app."
        #expect(OsascriptAdminRunner(helperFolder: nil, compiledSHA256: sha).unavailableReason == notCarried)
        for f in Self.files {
            let (dir, digest) = try helperFolder(leavingOut: f)
            defer { try? FileManager.default.removeItem(at: dir) }
            #expect(OsascriptAdminRunner(helperFolder: dir, compiledSHA256: digest).unavailableReason == notCarried, "missing \(f)")
        }
        let (dir, digest) = try helperFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(OsascriptAdminRunner(helperFolder: dir, compiledSHA256: sha).unavailableReason
                == "The helper inside this copy of Plateau has been changed. Download Plateau again.")
        #expect(OsascriptAdminRunner(helperFolder: dir, compiledSHA256: digest).unavailableReason == nil)
    }
}
