import Foundation
import Darwin

/// Finds the other app, which sets the same things Plateau does (the charger switch, macOS's Charge Limit).
/// Two programs changing them in turn would undo each other, and a check run beside the other app could
/// pass or fail because of what the other app did. Only process paths are looked at, and only whether
/// they contain "otherapp": nothing else about other processes is kept or shown.
public struct OtherBatteryApps: Equatable, Sendable {
    /// The other app itself is running.
    public var otherAppRunning = false
    /// Some other other-app process is running, most likely its privileged helper, which can stay
    /// running (and keep acting) after the app is quit.
    public var otherBackgroundRunning = false

    public init(otherAppRunning: Bool = false, otherBackgroundRunning: Bool = false) {
        self.otherAppRunning = otherAppRunning
        self.otherBackgroundRunning = otherBackgroundRunning
    }

    public static let none = OtherBatteryApps()

    /// Classifies executable paths (testable without real processes).
    public static func classify(paths: [String]) -> OtherBatteryApps {
        var r = OtherBatteryApps()
        for p in paths.map({ $0.lowercased() }) where p.contains("otherapp") {
            if p.contains("otherapp.app/") || p.contains("otherapp pro.app/") { r.otherAppRunning = true }
            else { r.otherBackgroundRunning = true }
        }
        return r
    }

    /// The running processes' executable paths, matched and then discarded.
    public static func scan() -> OtherBatteryApps {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buf = [CChar](repeating: 0, count: 4096)
        var matches: [String] = []
        for pid in pids.prefix(Int(max(n, 0))) where pid > 0 {
            guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { continue }
            let path = String(cString: buf)
            if path.lowercased().contains("otherapp") { matches.append(path) }
        }
        return classify(paths: matches)
    }

    /// `--others` exit status, for the install script: 0 nothing found, 3 the other app is running
    /// (install refuses), 4 only a background process (install warns and asks).
    public var exitCode: Int32 { otherAppRunning ? 3 : otherBackgroundRunning ? 4 : 0 }

    /// One line for logs and the app; nil when nothing was found.
    public var summary: String? {
        switch (otherAppRunning, otherBackgroundRunning) {
        case (true, _): return "the other app is running. Quit it first: it changes the same settings as Plateau."
        case (false, true): return "An other-app background process (probably its helper) is still running. It may change the charger or macOS's Charge Limit on its own."
        default: return nil
        }
    }
}
