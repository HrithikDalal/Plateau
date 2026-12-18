import Foundation
import Darwin

enum HelperError: Error, CustomStringConvertible, Equatable {
    case unsupported(String)
    case forbidden
    case belowFloor(Int?)
    case stateNotRecorded(String)
    /// The key didn't read back as the bytes just written (nil: unreadable).
    case notConfirmed(String, [UInt8]?)
    /// A conditional macOS-limit write found the preferences changed since Plateau last wrote them.
    case changedElsewhere

    var description: String {
        switch self {
        case .unsupported(let s): return s
        case .forbidden: return "Caller is not an administrator"
        case .belowFloor(let p):
            return "Refusing to run from battery on the charger at \(p.map { "\($0)%" } ?? "an unknown level") (floor \(HelperIPC.adapterOffFloorPercent)%)"
        case .stateNotRecorded(let why): return "Could not record the change for rollback, so it wasn't made: \(why)"
        case .notConfirmed(let key, let got):
            return "\(key) read back \(got.map { $0.map { String(format: "%02x", $0) }.joined(separator: " ") } ?? "nothing") after the write"
        case .changedElsewhere: return "macOS's Charge Limit was changed elsewhere since Plateau set it, so it was left as it is"
        }
    }
}

/// Checks that a file is root-owned and not writable by group/others (when we're root).
enum FileTrust {
    static func isTrusted(_ path: String, requireRoot: Bool) -> Bool {
        guard requireRoot else { return true }
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        return st.st_uid == 0 && (st.st_mode & 0o022) == 0
    }
}

/// Loads the root-owned write policy. Anything suspicious means "no writes".
enum PolicyLoader {
    static func load(path: String = WritePolicy.path) -> (WritePolicy, String) {
        var st = stat()
        guard stat(path, &st) == 0 else { return WritePolicy.load(data: nil, ownerUID: nil, mode: nil, identity: .current) }
        let data = FileManager.default.contents(atPath: path)
        return WritePolicy.load(data: data, ownerUID: st.st_uid, mode: UInt16(st.st_mode & 0o7777), identity: .current)
    }
}

/// Crash-safe record of what Plateau has changed, so rollback restores exactly that.
///
/// Decoded field by field: a record written by an older or newer helper still loads (a missing field
/// takes its default, an unknown one is ignored), so an upgrade never loses an outstanding change.
struct HelperState: Codable, Equatable {
    /// Bumped when the meaning of a field changes. A record from a newer schema is read but not trusted
    /// for values written back (LED byte, macOS's limit), only for which mechanisms need restoring.
    static let currentSchema = 1
    var schema = HelperState.currentSchema
    /// Mechanisms currently holding a non-default value: "adapter", "inhibit", "led", "macoslimit".
    var dirty: Set<String> = []
    /// LED byte read before Plateau first wrote the LED.
    var ledOriginal: UInt8?
    /// macOS's charge-limit preferences as they were before Plateau first changed them.
    var macOSLimitOriginal: MCLValues?
    /// What Plateau last wrote there (recorded before the write). A later restore leaves the
    /// preferences alone if they no longer hold this: someone has chosen a newer limit since.
    var macOSLimitWritten: MCLValues?

    init(dirty: Set<String> = [], ledOriginal: UInt8? = nil, macOSLimitOriginal: MCLValues? = nil,
         macOSLimitWritten: MCLValues? = nil) {
        self.dirty = dirty
        self.ledOriginal = ledOriginal
        self.macOSLimitOriginal = macOSLimitOriginal
        self.macOSLimitWritten = macOSLimitWritten
    }

    private enum CodingKeys: String, CodingKey { case schema, dirty, ledOriginal, macOSLimitOriginal, macOSLimitWritten }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 0
        dirty = try c.decodeIfPresent(Set<String>.self, forKey: .dirty) ?? []
        ledOriginal = try? c.decodeIfPresent(UInt8.self, forKey: .ledOriginal)
        macOSLimitOriginal = try? c.decodeIfPresent(MCLValues.self, forKey: .macOSLimitOriginal)
        macOSLimitWritten = try? c.decodeIfPresent(MCLValues.self, forKey: .macOSLimitWritten)
    }

    /// What an unreadable record is taken to mean: anything that only ever needs a default written back
    /// may be changed. Values to write back (LED byte, macOS's limit) are unknown, so those are left.
    static let assumedFromUnreadable = HelperState(dirty: ["adapter", "inhibit"])
}

/// Where the state lives. Injectable so tests can use a temp directory.
///
/// Several processes use the record: the daemon, `--verify-*` and `--reset`. Every change goes through
/// `update`, which takes an exclusive lock on a separate lock file (the record itself is replaced by an
/// atomic rename, so a lock on it would stay with the old file), re-reads the record from disk, applies
/// the change and saves, so no process can save over another's entry from a stale copy in memory. The
/// lock is held only for that file work, never across a hardware write or a wait.
struct HelperStateStore {
    var path: String = WritePolicy.statePath
    /// In production the file must be root-owned; values from a file that isn't are never written back.
    var requireRootOwner = true
    /// How long `update` waits for another process to finish its change.
    var lockTimeout: TimeInterval = 2

    var lockPath: String { path + ".lock" }
    /// Where an unreadable record is kept for inspection before it is replaced.
    var corruptCopyPath: String { path + ".corrupt" }

    struct Loaded {
        var state: HelperState
        /// The file is root-owned and not writable by others (always true when there's no file).
        var trusted: Bool
        /// The file exists but couldn't be decoded.
        var unreadable: Bool
    }

    /// Reads the record without locking (the atomic rename means a reader always sees a whole file).
    /// Values that would be written back are dropped unless the file is trusted and of a known schema.
    func read() -> Loaded {
        guard let d = FileManager.default.contents(atPath: path) else {
            return Loaded(state: HelperState(), trusted: true, unreadable: false)
        }
        guard var s = try? JSONDecoder().decode(HelperState.self, from: d) else {
            return Loaded(state: .assumedFromUnreadable, trusted: false, unreadable: true)
        }
        let trusted = FileTrust.isTrusted(path, requireRoot: requireRootOwner) && s.schema <= HelperState.currentSchema
        if !trusted {
            s.ledOriginal = nil
            s.macOSLimitOriginal = nil
            s.macOSLimitWritten = nil
        }
        return Loaded(state: s, trusted: trusted, unreadable: false)
    }

    /// Kept for callers that only need the state and its trust.
    func load() -> (HelperState, trusted: Bool) { let l = read(); return (l.state, l.trusted) }

    /// Locks, re-reads from disk, applies `change` and saves. Throws (and saves nothing) if the lock
    /// can't be taken in time, `change` throws, or the save fails. An unreadable record is copied to
    /// `corruptCopyPath` before it is replaced.
    @discardableResult
    func update(_ change: (inout HelperState) throws -> Void) throws -> HelperState {
        let fd = try lock()
        defer { flock(fd, LOCK_UN); close(fd) }
        let loaded = read()
        if loaded.unreadable {
            try? FileManager.default.removeItem(atPath: corruptCopyPath)
            try? FileManager.default.copyItem(atPath: path, toPath: corruptCopyPath)
        }
        var s = loaded.state
        s.schema = HelperState.currentSchema
        try change(&s)
        try save(s)
        return s
    }

    func save(_ s: HelperState) throws {
        try ensureDirectory()
        let data = try JSONEncoder().encode(s)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        chmod(path, 0o644)
    }

    private func ensureDirectory() throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
    }

    private func lock() throws -> Int32 {
        do { try ensureDirectory() } catch { throw HelperError.stateNotRecorded("\(error)") }
        let fd = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw HelperError.stateNotRecorded("can't open \(lockPath): \(String(cString: strerror(errno)))") }
        let deadline = Date().addingTimeInterval(lockTimeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard Date() < deadline else {
                close(fd)
                throw HelperError.stateNotRecorded("another Plateau process is changing the rollback record")
            }
            usleep(20_000)
        }
        return fd
    }
}

/// A lock the daemon holds for as long as it runs. `--verify-*` takes it too, without waiting, so a
/// supervised check never runs beside the daemon, even one that has stopped answering its socket.
enum ServiceLock {
    static let path = (WritePolicy.statePath as NSString).deletingLastPathComponent + "/helper-running.lock"

    /// Takes the lock without waiting. Returns the open descriptor (keep it open to hold the lock),
    /// or nil if another process holds it or it can't be opened.
    static func tryHold(path: String = ServiceLock.path) -> Int32? {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o755])
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return fd
    }

    static func release(_ fd: Int32) { flock(fd, LOCK_UN); close(fd) }
}

/// What putting macOS's Charge Limit back did.
enum MacOSLimitRestore: Equatable {
    case restored
    /// The record was cleared without writing, for the reason given.
    case leftAsIs(String)
    /// Writing or reading back failed; the record is kept for `--reset`.
    case failed

    var logLine: String {
        switch self {
        case .restored: return "macOS charge limit restored"
        case .leftAsIs(let why): return "macOS charge limit \(why): left as is"
        case .failed: return "macOS charge limit NOT restored"
        }
    }
}

/// Applies an `AppliedState` to the SMC, restricted by the probe, the write policy and the battery floor.
///
/// Every charger and charge-inhibit write is read back before it counts, and a mechanism leaves the
/// rollback record only once its key reads back at the default. `current` always follows the record:
/// whatever is still listed there is taken to be still changed, so the battery floor, the heartbeat
/// fallback and the app's next request keep retrying it.
final class SMCController {
    let smc: SMCAccess
    let probe: HardwareProbe
    let policy: WritePolicy
    let policyNote: String
    private let store: HelperStateStore
    /// Current battery percentage (IOKit in production), for the discharge floor.
    private let batteryPercent: () -> Int?
    /// macOS's charge-limit preferences (nil: not available, as in most tests).
    let macOSLimit: MacOSLimitAccess?
    private(set) var current = AppliedState.safeDefault
    private var state: HelperState
    /// The record on disk couldn't be decoded the last time it was read.
    private(set) var recordWasUnreadable = false

    init(smc: SMCAccess, probe: HardwareProbe, policy: WritePolicy, policyNote: String,
         store: HelperStateStore, batteryPercent: @escaping () -> Int?, macOSLimit: MacOSLimitAccess? = nil) {
        self.smc = smc
        self.probe = probe
        self.policy = policy
        self.policyNote = policyNote
        self.store = store
        self.batteryPercent = batteryPercent
        self.macOSLimit = macOSLimit
        let loaded = store.read()
        state = loaded.state
        recordWasUnreadable = loaded.unreadable
        current = Self.derive(from: state, previous: .safeDefault)
    }

    /// Production wiring: real SMC, root-owned policy and state, IOKit battery level.
    static func live() throws -> SMCController {
        let smc = try SMC()
        let probe = HardwareProber.probe(smc: smc)
        let (policy, note) = PolicyLoader.load()
        let reader = BatteryReader(smc: smc, probe: probe)
        return SMCController(smc: smc, probe: probe, policy: policy, policyNote: note,
                             store: HelperStateStore(), batteryPercent: { reader.read()?.percent },
                             macOSLimit: LiveMacOSLimit())
    }

    /// What the hardware is taken to hold, given the record: anything still listed is still changed.
    private static func derive(from s: HelperState, previous: AppliedState) -> AppliedState {
        var c = AppliedState.safeDefault
        c.holdOnDisconnect = previous.holdOnDisconnect
        if s.dirty.contains("adapter") { c.adapterEnabled = false }
        if s.dirty.contains("inhibit") { c.allowCharging = false }
        if s.dirty.contains("led") { c.led = previous.led == .system ? .off : previous.led }
        return c
    }

    private func reload() {
        let loaded = store.read()
        state = loaded.state
        recordWasUnreadable = loaded.unreadable
    }

    /// Locked read-modify-write of the record; the in-memory copy becomes what was saved.
    private func mutate(_ change: (inout HelperState) throws -> Void) throws {
        do { state = try store.update(change) }
        catch let e as HelperError { throw e }
        catch let e as SMC.SMCError { throw e }
        catch { throw HelperError.stateNotRecorded("\(error)") }
    }

    /// Records a mechanism as dirty/clean. Throws if it can't be persisted; callers must not write then.
    private func record(_ m: String, dirty: Bool) throws {
        try mutate { if dirty { $0.dirty.insert(m) } else { $0.dirty.remove(m) } }
    }

    /// Writes a key and reads it back. Throws unless it reads back exactly as written.
    private func writeConfirmed(_ key: String, _ bytes: [UInt8]) throws {
        try smc.write(key, bytes: bytes)
        let got = try? smc.read(key).bytes
        guard got == bytes else { throw HelperError.notConfirmed(key, got) }
    }

    private func writeAdapter(enabled: Bool) throws {
        guard let m = probe.adapterControl else { throw HelperError.unsupported("No adapter-control key on this Mac") }
        if !enabled {
            let p = batteryPercent()
            guard let p, p > HelperIPC.adapterOffFloorPercent else { throw HelperError.belowFloor(p) }
            try record("adapter", dirty: true)              // persisted BEFORE the write
        }
        try writeConfirmed(m == .chie ? SMCKeys.chie : SMCKeys.ch0i, SMCKeys.adapterBytes(enabled: enabled, method: m))
        // Read back at "on": the record can go. If saving that fails, it stays listed and is retried.
        if enabled { try? record("adapter", dirty: false) }
    }

    private func writeInhibit(_ inhibit: Bool) throws {
        guard let m = probe.chargeInhibit else { throw HelperError.unsupported("No charge-inhibit key on this Mac") }
        if inhibit { try record("inhibit", dirty: true) }
        switch m {
        case .chte:
            let size = try smc.keyInfo(SMCKeys.chte).size
            try writeConfirmed(SMCKeys.chte, SMCKeys.inhibitBytes(inhibit, method: .chte, size: size))
        case .ch0bc:
            let b = SMCKeys.inhibitBytes(inhibit, method: .ch0bc, size: 1)
            try writeConfirmed(SMCKeys.ch0b, b)
            try writeConfirmed(SMCKeys.ch0c, b)
        }
        if !inhibit { try? record("inhibit", dirty: false) }
    }

    /// The LED isn't read back: nothing shows that `ACLC` reads back what was written, and a mismatch
    /// there would keep `--reset` reporting an incomplete rollback for a light.
    private func writeLED(_ led: LEDState) throws {
        guard probe.magsafeLED else { throw HelperError.unsupported("No MagSafe LED key on this Mac") }
        if led == .system {
            // Only write back a byte recorded by this helper in a trusted file (an untrusted one is
            // dropped when the record is read).
            if let original = state.ledOriginal {
                try smc.write(SMCKeys.aclc, bytes: [original])
            }
            try? record("led", dirty: false)
        } else {
            let before = try (state.ledOriginal == nil ? smc.read(SMCKeys.aclc).bytes.first : nil)
            try mutate { s in
                if s.ledOriginal == nil { s.ledOriginal = before }
                s.dirty.insert("led")
            }
            try smc.write(SMCKeys.aclc, bytes: [SMCKeys.ledByte(led)])
        }
    }

    // MARK: macOS's Charge Limit

    /// Sets macOS's own Charge Limit. The values before Plateau's first change are recorded (and
    /// persisted) before anything is written, and the write is read back before it counts.
    ///
    /// If this call's write fails or doesn't read back, it is undone here, back to what the preferences
    /// held just before this call, and the record goes back to how it was. Nothing else is touched: a
    /// call that fails before writing (range, policy, record) changes nothing, and an earlier lift or a
    /// limit chosen in System Settings since is never overwritten by a later failure.
    /// `verifying`: the supervised `--verify-macos-limit` check, which runs before the policy allows it.
    ///
    /// `onlyIfUnchanged`: write only if the preferences still hold what Plateau last wrote (else
    /// `changedElsewhere`, the record cleared, nothing written). For the put-back after Top Up.
    func setMacOSLimit(_ percent: Int, verifying: Bool = false, onlyIfUnchanged: Bool = false) throws {
        guard policy.macOSChargeLimit || verifying else { throw HelperError.unsupported("Setting macOS's Charge Limit is disabled in the write policy") }
        guard MCLValues.allowedRange.contains(percent) else {
            throw HelperError.unsupported("macOS's Charge Limit can only be set between \(MCLValues.allowedRange.lowerBound)% and \(MCLValues.allowedRange.upperBound)%")
        }
        guard let macOSLimit else { throw HelperError.unsupported("macOS's charge-limit preferences aren't available") }
        let want = MCLValues(featureState: 1, limit: percent)
        let before = macOSLimit.read()
        if onlyIfUnchanged {
            reload()
            if let written = state.macOSLimitWritten, before != written {
                try? mutate { s in
                    s.dirty.remove("macoslimit")
                    s.macOSLimitOriginal = nil
                    s.macOSLimitWritten = nil
                }
                throw HelperError.changedElsewhere
            }
        }
        var wasRecorded = false
        var previousWritten: MCLValues?
        try mutate { s in
            wasRecorded = s.dirty.contains("macoslimit") && s.macOSLimitOriginal != nil
            previousWritten = s.macOSLimitWritten
            if !wasRecorded {
                s.macOSLimitOriginal = before
                s.dirty.insert("macoslimit")
            }
            s.macOSLimitWritten = want
        }
        do {
            try macOSLimit.write(want)
            macOSLimit.notifyChanged()
            let got = macOSLimit.read()
            guard got == want else { throw MacOSLimitError.notConfirmed(got) }
        } catch {
            undoOwnWrite(back: before, wasRecorded: wasRecorded, previousWritten: previousWritten)
            throw error
        }
    }

    /// Puts back what the preferences held just before a failed `setMacOSLimit`, and the record with it.
    /// If that can't be confirmed, the record stays as written (dirty) so `--reset` still knows.
    private func undoOwnWrite(back before: MCLValues, wasRecorded: Bool, previousWritten: MCLValues?) {
        guard let macOSLimit else { return }
        if macOSLimit.read() != before {
            guard (try? macOSLimit.write(before)) != nil else { return }
            macOSLimit.notifyChanged()
            guard macOSLimit.read() == before else { return }
        }
        try? mutate { s in
            if wasRecorded {
                s.macOSLimitWritten = previousWritten
            } else {
                s.dirty.remove("macoslimit")
                s.macOSLimitOriginal = nil
                s.macOSLimitWritten = nil
            }
        }
    }

    /// Puts macOS's charge-limit preferences back exactly as recorded before Plateau's first change.
    /// Only a value recorded by this helper in a trusted file is written back; otherwise the
    /// preferences are left alone and the record is cleared. Unless `force`, they're also left alone
    /// (record cleared) when they no longer hold what Plateau last wrote: a newer choice, made in
    /// System Settings or by another app, wins. `force` is for undoing Plateau's own just-made change.
    /// Returns nil when nothing is recorded.
    @discardableResult
    func restoreMacOSLimit(force: Bool = false) -> MacOSLimitRestore? {
        reload()
        guard state.dirty.contains("macoslimit") else { return nil }
        guard let macOSLimit else { return .failed }
        func clear() -> Bool {
            (try? mutate { s in
                s.dirty.remove("macoslimit")
                s.macOSLimitOriginal = nil
                s.macOSLimitWritten = nil
            }) != nil
        }
        guard let original = state.macOSLimitOriginal else {
            return clear() ? .leftAsIs("record untrusted or missing") : .failed
        }
        if !force, let written = state.macOSLimitWritten, macOSLimit.read() != written {
            return clear() ? .leftAsIs("changed since Plateau set it") : .failed
        }
        do {
            try macOSLimit.write(original)
            macOSLimit.notifyChanged()
        } catch { return .failed }
        guard macOSLimit.read() == original else { return .failed }
        return clear() ? .restored : .failed
    }

    /// True while Plateau has changed macOS's Charge Limit and not put it back.
    var macOSLimitChanged: Bool { state.dirty.contains("macoslimit") }

    /// Applies what the policy permits; returns the parts that were refused.
    @discardableResult
    func apply(_ requested: AppliedState) throws -> [String] {
        let (s, refused) = policy.permit(requested)
        // Adapter first when re-enabling, so the Mac is never left without power.
        if s.adapterEnabled != current.adapterEnabled {
            try writeAdapter(enabled: s.adapterEnabled)
            current.adapterEnabled = s.adapterEnabled
        }
        if s.allowCharging != current.allowCharging {
            try writeInhibit(!s.allowCharging)
            current.allowCharging = s.allowCharging
        }
        if s.led != current.led {
            try writeLED(s.led)
            current.led = s.led
        }
        current.holdOnDisconnect = s.holdOnDisconnect
        return refused
    }

    /// Re-enables the adapter if the battery has reached the floor. Returns true if it acted.
    @discardableResult
    func enforceFloor() -> Bool {
        guard !current.adapterEnabled else { return false }
        if let p = batteryPercent(), p > HelperIPC.adapterOffFloorPercent { return false }
        if (try? writeAdapter(enabled: true)) != nil { current.adapterEnabled = true; return true }
        return false
    }

    /// Before system sleep: never leave the Mac draining on its charger while nothing can supervise it.
    func prepareForSleep() {
        reload()
        if !current.adapterEnabled || state.dirty.contains("adapter") {
            if (try? writeAdapter(enabled: true)) != nil { current.adapterEnabled = true }
        }
    }

    /// Restores every mechanism recorded as changed. Always permitted, whatever the policy says,
    /// because it only ever moves back to the Mac's default. Afterwards `current` is what the record
    /// says: a restore that didn't read back stays listed (and changed) and is retried by the next
    /// rollback, request, floor check or sleep.
    ///
    /// macOS's Charge Limit is a lasting setting, like the one in System Settings, not a temporary
    /// override: start-up, the watchdog, sleep and the app's own reset leave it alone. Only an explicit
    /// `--reset` (which uninstalling runs) or the app's "restore" request puts it back.
    @discardableResult
    func rollBack(why: String, includingMacOSLimit: Bool = false) -> [String] {
        var restored: [String] = []
        reload()   // another process (e.g. --verify-*) may have recorded changes
        if recordWasUnreadable {
            restored.append("rollback record unreadable (a copy is kept at \(store.corruptCopyPath)): charger defaults restored; if Plateau had changed macOS's Charge Limit, check it in System Settings")
        }
        var dirty = state.dirty
        // A mechanism listed for a key this Mac doesn't have can't have been written (e.g. a corrupt
        // record, which is read as "everything may be dirty"). Clear it, or --reset could never succeed.
        for (m, present) in [("adapter", probe.adapterControl != nil), ("inhibit", probe.chargeInhibit != nil),
                             ("led", probe.magsafeLED)] where dirty.contains(m) && !present {
            try? record(m, dirty: false)
            dirty.remove(m)
            restored.append("\(m): no such key on this Mac, record cleared")
        }
        if dirty.contains("adapter") {
            do { try writeAdapter(enabled: true); restored.append("adapter re-enabled") }
            catch { log("adapter NOT re-enabled: \(error)") }
        }
        if dirty.contains("inhibit") {
            do { try writeInhibit(false); restored.append("charging allowed") }
            catch { log("charging NOT allowed again: \(error)") }
        }
        if dirty.contains("led") {
            let hadOriginal = state.ledOriginal != nil
            if (try? writeLED(.system)) != nil {
                restored.append(hadOriginal ? "LED restored" : "LED record untrusted or missing: left as is")
            }
        }
        if includingMacOSLimit, dirty.contains("macoslimit") {
            restored.append((restoreMacOSLimit() ?? .failed).logLine)
        }
        reload()
        current = Self.derive(from: state, previous: current)
        if !restored.isEmpty { log("rollback (\(why)): \(restored.joined(separator: ", "))") }
        if !state.dirty.isEmpty { log("rollback (\(why)) incomplete: still recorded as changed: \(state.dirty.sorted().joined(separator: ", "))") }
        return restored
    }

    private func log(_ s: String) { fputs("[plateau-helper] \(s)\n", stderr) }

    /// True if the on-disk record lists any mechanism Plateau changed and hasn't restored.
    var hasOutstandingChanges: Bool { !store.read().state.dirty.isEmpty }

    /// The mechanisms the on-disk record still lists.
    var outstandingChanges: [String] { store.read().state.dirty.sorted() }

    /// Clears a mechanism's record once its key has been read back at the default value.
    func confirmRestored(_ m: String) {
        try? record(m, dirty: false)
        current = Self.derive(from: state, previous: current)
    }

    /// Used by --verify-*: records a mechanism as dirty before a supervised write.
    func recordForVerification(_ m: String) throws { try record(m, dirty: true) }

    var recordedLEDOriginal: UInt8? { state.ledOriginal }
    func recordLEDOriginalIfNeeded() throws {
        reload()
        guard state.ledOriginal == nil else { return }
        let byte = try smc.read(SMCKeys.aclc).bytes.first
        try mutate { s in if s.ledOriginal == nil { s.ledOriginal = byte } }
    }
}
