import CryptoKit
import Foundation

/// One root action for `plateau-admin.sh`: its fixed arguments, and the line the app shows while macOS
/// asks for the password. macOS 27 ignores AppleScript's `with prompt` text and shows its own dialog,
/// so `prompt` never reaches macOS.
struct AdminRequest: Equatable {
    let arguments: [String]
    let prompt: String
}

/// What came back from macOS's password prompt and the root script.
enum AdminOutcome: Equatable {
    /// The person pressed Cancel (or Don't Allow): nothing ran.
    case cancelled
    /// The script ran to its end. `status` is the action's exit status; `output` is what it printed,
    /// without the exit line.
    case finished(status: Int32, output: String)
    /// The script didn't run, or didn't finish.
    case couldNotRun(String)

    static let exitLinePrefix = "plateau-admin-exit: "

    /// Reads osascript's result. `plateau-admin.sh` always exits 0 and ends with its exit line,
    /// because AppleScript drops a script's output when it exits non-zero (seen on macOS 27.3).
    /// Cancel is AppleScript error -128; its wording is translated, so only the number is matched.
    static func parse(osascriptStatus: Int32, stdout: String, stderr: String) -> AdminOutcome {
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard osascriptStatus == 0 else {
            if err.contains("(-128)") { return .cancelled }
            return .couldNotRun(err.isEmpty ? "macOS's password prompt failed (status \(osascriptStatus))." : err)
        }
        var lines = stdout.components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard let last = lines.last, last.hasPrefix(exitLinePrefix),
              let status = Int32(last.dropFirst(exitLinePrefix.count).trimmingCharacters(in: .whitespaces)) else {
            return .couldNotRun("Plateau's admin script didn't finish.")
        }
        lines.removeLast()
        return .finished(status: status, output: lines.joined(separator: "\n"))
    }
}

/// Builds the one AppleScript command that runs `plateau-admin.sh` as root.
enum AdminScript {
    /// The root shell's whole environment. `do shell script` as root otherwise inherits the user's
    /// PATH, with folders the user can write to ahead of /usr/bin (seen on macOS 27.3).
    static let cleanEnvironment = "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root"

    /// `s` as one single-quoted shell word.
    static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    static func source(scriptPath: String, request: AdminRequest) -> String {
        let words = ([scriptPath] + request.arguments).map(shellQuoted).joined(separator: " ")
        let command = "\(cleanEnvironment) /bin/zsh -f \(words)"
        let literal = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(literal)\" with administrator privileges without altering line endings"
    }
}

/// Runs root actions. The app uses `OsascriptAdminRunner`; the tests pass a fake.
@MainActor
protocol AdminRunner: AnyObject {
    /// Why this copy of Plateau can't run admin actions, or nil.
    var unavailableReason: String? { get }
    func run(_ request: AdminRequest, completion: @escaping @MainActor (AdminOutcome) -> Void)
}

/// Runs `plateau-admin.sh` from the app bundle's Contents/Resources/Helper through `osascript`, so
/// macOS shows its own administrator password dialog. One action at a time.
@MainActor
final class OsascriptAdminRunner: AdminRunner {
    static let requiredFiles = ["com.plateau.helper", "com.plateau.helper.plist", "install-helper.sh",
                                "uninstall-helper.sh", "plateau-admin.sh"]
    /// Asked each time: Plateau may be moved, to Applications say, while it's open.
    var unavailableReason: String? {
        if let unavailableAtLaunch { return unavailableAtLaunch }
        return FileManager.default.fileExists(atPath: scriptPath) ? nil : Self.moved
    }
    private static let moved = "Plateau was moved or replaced while it was open. Quit it and open it again."
    /// Before asking for the password: another version put in this one's place has a script too, but not
    /// the helper this one was built with. Reads the whole helper, so not for each redraw.
    var reasonNotToAsk: String? {
        unavailableReason ?? (Self.check(helperFolder, compiledSHA256) == nil ? nil : Self.moved)
    }
    private let unavailableAtLaunch: String?
    private let helperFolder: URL?
    private let compiledSHA256: String
    private let scriptPath: String
    private var pending: (@MainActor (AdminOutcome) -> Void)?

    init(helperFolder: URL?, compiledSHA256: String) {
        self.helperFolder = helperFolder
        self.compiledSHA256 = compiledSHA256
        scriptPath = helperFolder?.appendingPathComponent("plateau-admin.sh").path ?? ""
        unavailableAtLaunch = Self.check(helperFolder, compiledSHA256)
    }

    private static func check(_ folder: URL?, _ expected: String) -> String? {
        let notCarried = "This copy of Plateau doesn't carry its helper. Use the app from the release zip or from make app."
        guard let folder else { return notCarried }
        let fm = FileManager.default
        guard requiredFiles.allSatisfy({ fm.fileExists(atPath: folder.appendingPathComponent($0).path) }),
              let data = try? Data(contentsOf: folder.appendingPathComponent("com.plateau.helper")) else { return notCarried }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == expected ? nil : "The helper inside this copy of Plateau has been changed. Download Plateau again."
    }

    func run(_ request: AdminRequest, completion: @escaping @MainActor (AdminOutcome) -> Void) {
        if let why = reasonNotToAsk { completion(.couldNotRun(why)); return }
        guard pending == nil else { completion(.couldNotRun("Another helper action is running.")); return }
        pending = completion
        let source = AdminScript.source(scriptPath: scriptPath, request: request)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Self.runOsascript(source)
            Task { @MainActor in self?.finish(outcome) }
        }
    }

    private func finish(_ outcome: AdminOutcome) {
        let completion = pending
        pending = nil
        completion?(outcome)
    }

    /// osascript with only a system PATH. `do shell script` hands osascript's environment to the root
    /// /bin/sh (bash 3.2), which acts on variables such as SHELLOPTS and PS4 before `env -i` runs, so
    /// nothing from the app's environment may reach it.
    nonisolated static func makeProcess(source: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        return process
    }

    /// Blocks until osascript ends: the password dialog, then the root script.
    nonisolated private static func runOsascript(_ source: String) -> AdminOutcome {
        let process = makeProcess(source: source)
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { return .couldNotRun("Couldn't open macOS's password prompt: \(error.localizedDescription)") }
        // Errors are short; reading stderr on its own thread means neither pipe can fill and stall the other.
        let errData = ErrorCollector()
        let reading = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: reading) { errData.data = err.fileHandleForReading.readDataToEndOfFile() }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        reading.wait()
        return AdminOutcome.parse(osascriptStatus: process.terminationStatus,
                                  stdout: String(decoding: outData, as: UTF8.self),
                                  stderr: String(decoding: errData.data, as: UTF8.self))
    }
}

/// stderr's bytes, written on the reading queue and read only after `reading.wait()`.
private final class ErrorCollector: @unchecked Sendable {
    var data = Data()
}
