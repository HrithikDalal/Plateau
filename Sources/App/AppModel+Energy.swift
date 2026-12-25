import AppKit
import Foundation

// "Apps using significant energy": macOS's own `top` reports each process's energy impact (the score
// Activity Monitor's Energy tab shows) without privileges. It's a relative score, not watts, so the
// feature is Approximate. Lives app-side: Core and Hardware are part of the helper's build ID.

/// One process's energy impact from one `top` sample.
struct ProcessEnergy: Equatable, Sendable {
    var pid: Int32
    /// `top`'s command column: at most 16 characters.
    var command: String
    var impact: Double
}

enum EnergyUsage {
    /// The arguments: two samples a second apart (the first sample's power column is always zero),
    /// sorted by power, the top `count` rows, three columns. Read-only; no privileges needed.
    static func topArguments(count: Int = 12) -> [String] {
        ["-l", "2", "-s", "1", "-o", "power", "-stats", "pid,command,power", "-n", String(count)]
    }

    /// Rows of the last sample in `top`'s output. Header lines and anything unparsable are skipped; a
    /// command name with spaces is kept whole (the PID is the first field and the power the last).
    static func parse(_ output: String, excludingPID: Int32? = nil) -> [ProcessEnergy] {
        let lines = output.components(separatedBy: .newlines)
        guard let lastHeader = lines.lastIndex(where: { $0.hasPrefix("PID") && $0.contains("POWER") }) else { return [] }
        return lines[(lastHeader + 1)...].compactMap { line -> ProcessEnergy? in
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 3, let pid = Int32(fields[0]), let impact = Double(fields[fields.count - 1]),
                  impact.isFinite, impact >= 0, pid != excludingPID else { return nil }
            return ProcessEnergy(pid: pid, command: fields[1..<(fields.count - 1)].joined(separator: " "), impact: impact)
        }
    }

    /// What's worth showing: a score of at least `minimum`, highest first, at most `limit` rows.
    static func significant(_ rows: [ProcessEnergy], minimum: Double = 1.0, limit: Int = 6) -> [ProcessEnergy] {
        Array(rows.filter { $0.impact >= minimum }.sorted { $0.impact > $1.impact }.prefix(limit))
    }
}

/// The result of one read: rows, or why there are none.
enum EnergyReading: Equatable, Sendable {
    case rows([ProcessEnergy])
    case failed(String)
}

/// Runs `/usr/bin/top` once, bounded by a timeout so a hung `top` can't stall anything.
enum EnergyReader {
    static func read(timeout: TimeInterval = 10) -> EnergyReading {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        task.arguments = EnergyUsage.topArguments()
        let out = Pipe()
        task.standardOutput = out
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return .failed("couldn't run top") }
        let child = task.processIdentifier
        let done = DispatchSemaphore(value: 0)
        let box = EnergyOutputBox()
        DispatchQueue.global().async {
            box.set(out.fileHandleForReading.readDataToEndOfFile())
            // After a timeout Foundation can keep `task`, and with it this pipe, for good.
            try? out.fileHandleForReading.close()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            task.terminate()
            return .failed("top took too long")
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return .failed("top exited \(task.terminationStatus)") }
        // `top` itself always shows up busy in its own sample.
        return .rows(EnergyUsage.parse(String(decoding: box.get(), as: UTF8.self), excludingPID: child))
    }
}

private final class EnergyOutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// A row on screen: an app's name where the process belongs to one, else the process name.
struct EnergyUser: Equatable, Identifiable {
    var id: Int32 { pid }
    var pid: Int32
    var name: String
    var impact: Double
    /// A regular app (in the Dock), as opposed to a background or system process.
    var isApp: Bool
}

/// Reads energy use when a screen showing it asks, at most every `interval`, never while a read runs.
@Observable
@MainActor
final class EnergyMonitor {
    private(set) var users: [EnergyUser] = []
    private(set) var lastRead: Date?
    /// Why the last read gave nothing, in plain words; nil after a good read.
    private(set) var problem: String?
    private(set) var reading = false

    static let interval: TimeInterval = 30

    /// Replaces `top` (tests, the simulator). Nil: the real `top`, off the main thread.
    @ObservationIgnored private let read: (() -> EnergyReading)?
    /// Names processes. Nil: from the running apps.
    @ObservationIgnored private let nameFor: ((ProcessEnergy) -> (String, Bool))?

    init(read: (() -> EnergyReading)? = nil, nameFor: ((ProcessEnergy) -> (String, Bool))? = nil) {
        self.read = read
        self.nameFor = nameFor
    }

    /// The simulator's list: plausible names, no real processes.
    static func simulated() -> EnergyMonitor {
        EnergyMonitor(read: {
            .rows([ProcessEnergy(pid: 9001, command: "Web browser", impact: 18.4),
                   ProcessEnergy(pid: 9002, command: "Video call", impact: 11.2),
                   ProcessEnergy(pid: 9003, command: "Photo editor", impact: 6.5),
                   ProcessEnergy(pid: 9004, command: "WindowServer", impact: 4.1),
                   ProcessEnergy(pid: 9005, command: "mds_stores", impact: 1.8)])
        }, nameFor: { row in (row.command, !["WindowServer", "mds_stores"].contains(row.command)) })
    }

    /// Reads if the last read is older than `interval` (or `force`), and none is running.
    func refresh(now: Date, force: Bool = false) {
        guard !reading else { return }
        if !force, let lastRead, now >= lastRead, now.timeIntervalSince(lastRead) < Self.interval { return }
        lastRead = now
        if let read {
            absorb(read())
            return
        }
        reading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = EnergyReader.read()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.reading = false
                    self?.absorb(result)
                }
            }
        }
    }

    func absorb(_ result: EnergyReading) {
        switch result {
        case .failed(let why):
            problem = "Couldn't read energy use: \(why)."
            // The last good list stays: one bad read isn't news.
        case .rows(let rows):
            problem = nil
            users = EnergyUsage.significant(rows).map { row in
                let (name, isApp) = nameFor?(row) ?? Self.runningAppName(row)
                return EnergyUser(pid: row.pid, name: name, impact: row.impact, isApp: isApp)
            }
        }
    }

    /// The app's full name for a process that belongs to a regular app; `top`'s short name otherwise.
    private static func runningAppName(_ row: ProcessEnergy) -> (String, Bool) {
        if let app = NSRunningApplication(processIdentifier: row.pid), app.activationPolicy == .regular,
           let name = app.localizedName {
            return (name, true)
        }
        return (row.command, false)
    }
}
