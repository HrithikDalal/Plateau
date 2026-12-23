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

/// Exit statuses the scripts rely on. Kept here, not in the CLI, so the tests cover them.
enum HelperExit {
    /// `--reset`:
    /// - 0: nothing outstanding;
    /// - 1: the charger or charging is still recorded as changed (uninstall must stop);
    /// - 3: only macOS's Charge Limit couldn't be put back; the charger and
    ///   charging are at their defaults (uninstall may go on with `--accept-leftovers`);
    /// - 4: nothing is recorded, but the charger key doesn't read its default (another app, or a record
    ///   removed by hand): uninstall stops until that's understood.
    static func reset(outstanding: [String], unrecorded: Bool = false) -> Int32 {
        if !Set(outstanding).isSubset(of: Set<String>([.macOSLimit])) { return 1 }
        if unrecorded { return 4 }          // checked before leftovers: exit 3 must never hide it
        return outstanding.isEmpty ? 0 : 3
    }
}

/// Checks that a file is root-owned and not writable by group/others (when we're root).
enum FileTrust {
    static func isTrusted(_ path: String, requireRoot: Bool) -> Bool {
        guard requireRoot else { return true }
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        return st.st_uid == 0 && (st.st_mode & 0o022) == 0 && folderIsTrusted(path)
    }

    /// The folder holding `path` is a real folder, root-owned and not writable by group or others, so
    /// nobody but root can swap the file inside it.
    static func folderIsTrusted(_ path: String) -> Bool {
        var st = stat()
        let dir = (path as NSString).deletingLastPathComponent
        guard lstat(dir, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        return st.st_uid == 0 && (st.st_mode & 0o022) == 0
    }

    enum Opened { case missing, notAFile(String), file(data: Data, ownerUID: uid_t, mode: UInt16) }

    /// Opens without following a symbolic link and reads the file that was opened, so the owner and
    /// mode checked are those of the bytes read (not of whatever the path pointed at a moment before).
    static func read(_ path: String) -> Opened {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            let e = errno
            // ENOTDIR: part of the folder path isn't a folder, so no file can be there.
            return e == ENOENT || e == ENOTDIR ? .missing : .notAFile(e == ELOOP ? "a symbolic link" : String(cString: strerror(e)))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return .notAFile("not a regular file") }
        guard let data = try? handle.readToEnd() else { return .notAFile("unreadable") }
        return .file(data: data, ownerUID: st.st_uid, mode: UInt16(st.st_mode & 0o7777))
    }

    /// Writes `data` to a private temporary file beside `path` (created new, never through a symbolic
    /// link, mode 644 set on the open file, and root:wheel when `ownedByRoot`), syncs it to disk, and
    /// renames it over `path`. So nothing in the folder can redirect the write, and a crash or a power
    /// cut leaves the old file or the new one, never a part of one. Used for every file the helper
    /// keeps: the policy, the check records and the rollback record.
    static func writeAtomically(_ data: Data, to path: String, ownedByRoot: Bool) throws {
        let tmp = path + ".tmp-\(getpid())-\(UUID().uuidString)"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw FileWriteError(path: path, step: .create, errno: errno) }
        var failed: (FileWriteError.Step, Int32)?
        if fchmod(fd, 0o644) != 0 || (ownedByRoot && fchown(fd, 0, 0) != 0) {
            failed = (.ownership, errno)
        } else {
            let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if written != data.count { failed = (.write, written < 0 ? errno : EIO) }
            else if fsync(fd) != 0 { failed = (.write, errno) }
        }
        close(fd)
        if failed == nil, rename(tmp, path) != 0 { failed = (.write, errno) }
        if let (step, code) = failed {
            unlink(tmp)
            throw FileWriteError(path: path, step: step, errno: code)
        }
    }
}

/// Why `FileTrust.writeAtomically` wrote nothing.
struct FileWriteError: Error, CustomStringConvertible {
    enum Step { case create, ownership, write }
    let path: String
    let step: Step
    let errno: Int32
    var description: String {
        let what = step == .create ? "can't create a file beside" : step == .ownership ? "can't set the owner and mode of" : "can't save"
        return "\(what) \(path): \(String(cString: strerror(errno)))"
    }
}

/// Loads the root-owned write policy. Anything suspicious means "no writes".
enum PolicyLoader {
    static func load(path: String = WritePolicy.path, folderMustBeRoot: Bool = true,
                     identity: MachineIdentity = .current) -> (WritePolicy, String) {
        switch FileTrust.read(path) {
        case .missing:
            return WritePolicy.load(data: nil, ownerUID: nil, mode: nil, identity: identity)
        case .notAFile(let why):
            return (.disabled, "Policy file is \(why): ignored, writes disabled.")
        case .file(let data, let uid, let mode):
            if folderMustBeRoot && !FileTrust.folderIsTrusted(path) {
                return (.disabled, "Policy folder isn't root-owned, or others can write to it: ignored, writes disabled.")
            }
            // The file alone decides what may be written: its switches, this Mac's stamp and the
            // version of the check that passed (security audit L1). A check's record is for showing.
            return WritePolicy.load(data: data, ownerUID: uid, mode: mode, identity: identity)
        }
    }
}

/// What the rollback record lists as changed (architect 13: no bare strings in root code). The raw values
/// are the record's spelling on disk, frozen by `RollbackRecordGoldenTests`: never rename one.
enum Mechanism: String, CaseIterable, Sendable, CustomStringConvertible {
    case adapter, inhibit
    case macOSLimit = "macoslimit"

    var description: String { rawValue }

    /// Names a Plateau from before wrote that no longer mean anything: the MagSafe light (`led`, removed
    /// 2026-12-22). Dropped when a record is read, so they never count as outstanding. Never reuse one.
    static let retired: Set<String> = ["led"]
}

/// The record keeps its names as strings, so a name from a newer helper survives a round trip through an
/// older one (and keeps counting as outstanding) instead of failing to decode the whole record.
extension Set where Element == String {
    func contains(_ m: Mechanism) -> Bool { contains(m.rawValue) }
    mutating func insert(_ m: Mechanism) { insert(m.rawValue) }
    mutating func remove(_ m: Mechanism) { remove(m.rawValue) }
    init(_ ms: [Mechanism]) { self.init(ms.map(\.rawValue)) }
}

/// Crash-safe record of what Plateau has changed, so rollback restores exactly that.
///
/// Decoded field by field: a record written by an older or newer helper still loads (a missing field
/// takes its default, an unknown one is ignored), so an upgrade never loses an outstanding change.
struct HelperState: Codable, Equatable {
    /// Bumped when the meaning of a field changes. A record from a newer schema is read but not trusted
    /// for values written back (macOS's limit), only for which mechanisms need restoring.
    static let currentSchema = 1
    var schema = HelperState.currentSchema
    /// Mechanisms currently holding a non-default value (`Mechanism` raw values; an unknown name from a
    /// newer helper is kept and counts as outstanding).
    var dirty: Set<String> = []
    /// macOS's charge-limit preferences as they were before Plateau first changed them.
    var macOSLimitOriginal: MCLValues?
    /// What Plateau last wrote there (recorded before the write). A later restore leaves the
    /// preferences alone if they no longer hold this: someone has chosen a newer limit since.
    var macOSLimitWritten: MCLValues?
    /// Engineer E14: entries of `dirty` that are there only because an unreadable record was taken to
    /// mean "may be changed" (`assumedFromUnreadable`), not because Plateau recorded a write. Kept on disk
    /// once the record is rewritten, so a restart still knows. Written only when not empty: every other
    /// record keeps its format, and an older helper ignores the field (records are read field by field).
    var assumed: Set<String> = []
    /// Call 3: what an open macOS-limit check found and must leave behind, set before its first write
    /// and cleared once macOS reports it again. Start-up puts it back after a crash; the setup runner
    /// follows it until macOS takes it. Written only when set, so every other record keeps its format.
    var checkRestore: MCLValues?

    init(dirty: Set<String> = [], macOSLimitOriginal: MCLValues? = nil,
         macOSLimitWritten: MCLValues? = nil, assumed: Set<String> = [], checkRestore: MCLValues? = nil) {
        self.dirty = dirty
        self.macOSLimitOriginal = macOSLimitOriginal
        self.macOSLimitWritten = macOSLimitWritten
        self.assumed = assumed
        self.checkRestore = checkRestore
    }

    /// A record from before the MagSafe light was removed may hold `ledOriginal`: ignored.
    private enum CodingKeys: String, CodingKey { case schema, dirty, macOSLimitOriginal, macOSLimitWritten, assumed, checkRestore }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schema, forKey: .schema)
        try c.encode(dirty, forKey: .dirty)
        try c.encodeIfPresent(macOSLimitOriginal, forKey: .macOSLimitOriginal)
        try c.encodeIfPresent(macOSLimitWritten, forKey: .macOSLimitWritten)
        if !assumed.isEmpty { try c.encode(assumed, forKey: .assumed) }
        try c.encodeIfPresent(checkRestore, forKey: .checkRestore)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 0
        dirty = (try c.decodeIfPresent(Set<String>.self, forKey: .dirty) ?? []).subtracting(Mechanism.retired)
        macOSLimitOriginal = try? c.decodeIfPresent(MCLValues.self, forKey: .macOSLimitOriginal)
        macOSLimitWritten = try? c.decodeIfPresent(MCLValues.self, forKey: .macOSLimitWritten)
        assumed = (((try? c.decodeIfPresent(Set<String>.self, forKey: .assumed)) ?? nil) ?? []).subtracting(Mechanism.retired)
        checkRestore = try? c.decodeIfPresent(MCLValues.self, forKey: .checkRestore)
    }

    /// What an unreadable record is taken to mean: anything that only ever needs a default written back
    /// may be changed. Values to write back (macOS's limit) are unknown, so those are left.
    /// Marked as assumed: nothing says Plateau changed them.
    static let assumedFromUnreadable = HelperState(dirty: Set<String>([.adapter, .inhibit]), assumed: Set<String>([.adapter, .inhibit]))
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
    /// How long `update` waits for an older build's process to finish its change (`oldLockPath`). Short:
    /// such a process holds it only for its file work, and anyone may hold that world-readable file.
    var oldLockTimeout: TimeInterval = 0.5

    /// In the root-only `locks` folder (`LockFile`), not beside the record where any account could open it.
    var lockPath: String {
        LockFile.folder(beside: path) + "/" + ((path as NSString).lastPathComponent as NSString).deletingPathExtension + ".lock"
    }
    /// Where builds from before the `locks` folder lock the record: beside it. Such a build may still
    /// change the record (the helper still installed while this build's commands run by hand, or an older
    /// copy run by hand beside this build's daemon), so `update` takes this lock too when the file is
    /// there. Never created here (security audit H1).
    var oldLockPath: String { path + ".lock" }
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
        let d: Data, owner: uid_t, mode: UInt16
        switch FileTrust.read(path) {
        case .missing: return Loaded(state: HelperState(), trusted: true, unreadable: false)
        case .notAFile: return Loaded(state: .assumedFromUnreadable, trusted: false, unreadable: true)
        case .file(let data, let uid, let m): (d, owner, mode) = (data, uid, m)
        }
        guard var s = try? JSONDecoder().decode(HelperState.self, from: d) else {
            return Loaded(state: .assumedFromUnreadable, trusted: false, unreadable: true)
        }
        // Owner and mode of the file actually read (not a second look at the path).
        let fileTrusted = !requireRootOwner || (owner == 0 && mode & 0o022 == 0 && FileTrust.folderIsTrusted(path))
        let trusted = fileTrusted && s.schema <= HelperState.currentSchema
        if !trusted {
            s.macOSLimitOriginal = nil
            s.macOSLimitWritten = nil
            s.checkRestore = nil
            s.assumed = []          // an untrusted record can't make a listed change look like a guess
        }
        return Loaded(state: s, trusted: trusted, unreadable: false)
    }

    /// Kept for callers that only need the state and its trust.
    func load() -> (HelperState, trusted: Bool) { let l = read(); return (l.state, l.trusted) }

    /// Locks, re-reads from disk, applies `change` and saves. Throws (and saves nothing) if the lock
    /// can't be taken in time, `change` throws, or the save fails. An unreadable record is copied to
    /// `corruptCopyPath` before it is replaced. While an older build holds `oldLockPath` past
    /// `oldLockTimeout`, a new entry isn't recorded (its save could drop it), but clearing goes ahead.
    @discardableResult
    func update(_ change: (inout HelperState) throws -> Void) throws -> HelperState {
        let fd = try lock()
        defer { flock(fd, LOCK_UN); close(fd) }
        let older = lockOldName()
        defer { if case .held(let o) = older { flock(o, LOCK_UN); close(o) } }
        let loaded = read()
        if loaded.unreadable {
            try? FileManager.default.removeItem(atPath: corruptCopyPath)
            try? FileManager.default.copyItem(atPath: path, toPath: corruptCopyPath)
        }
        var s = loaded.state
        s.schema = HelperState.currentSchema
        try change(&s)
        s.assumed.formIntersection(s.dirty)
        // A new change is recorded only where nobody but root could alter or remove the record, or a
        // rollback might not know what to restore. Clearing is always allowed, so reset can finish.
        let adds = !s.dirty.isSubset(of: loaded.state.dirty)
        if requireRootOwner, adds, !FileTrust.folderIsTrusted(path) {
            throw HelperError.stateNotRecorded("\((path as NSString).deletingLastPathComponent) isn't root-owned, or others can write to it")
        }
        if adds, case .busy = older {
            throw HelperError.stateNotRecorded("an older Plateau helper is changing the rollback record")
        }
        try save(s)
        return s
    }

    /// Writes a private temporary file (created new, never through a symbolic link, mode set on the
    /// open file) and renames it over the record, so nothing in the folder can redirect the write.
    func save(_ s: HelperState) throws {
        try ensureDirectory()
        let data = try JSONEncoder().encode(s)
        do { try FileTrust.writeAtomically(data, to: path, ownedByRoot: false) }
        catch { throw HelperError.stateNotRecorded("\(error)") }
    }

    private func ensureDirectory() throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
    }

    private enum OldNameLock { case absent, held(Int32), busy }

    /// Takes `oldLockPath` if the file is there (never created, never through a link), waiting up to
    /// `oldLockTimeout` for an older build to finish its change.
    private func lockOldName() -> OldNameLock {
        let fd = open(oldLockPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return .absent }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { close(fd); return .absent }
        let deadline = Date().addingTimeInterval(oldLockTimeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { close(fd); return .absent }
            guard Date() < deadline else { close(fd); return .busy }
            usleep(20_000)
        }
        return .held(fd)
    }

    private func lock() throws -> Int32 {
        do { try ensureDirectory() } catch { throw HelperError.stateNotRecorded("\(error)") }
        let fd = LockFile.open(lockPath)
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

/// Lock files live in `locks/`, a folder only its owner (root, in production) can enter: anyone who can
/// open a lock file can hold it (flock works on a read-only descriptor), and could then stop the daemon
/// starting or freeze the rollback record (security audit H1). The old names beside the record
/// (`helper-state.json.lock`, `helper-running.lock`) are never created here, and nothing that keeps
/// the daemon from starting or the record from clearing waits on them: a descriptor someone already
/// holds on one of them still works, so new names are what count. They are only looked at, when there,
/// to keep clear of a helper from before (`HelperStateStore.oldLockPath`, `ServiceLock.oldPath`).
/// Installing and uninstalling remove the old files.
enum LockFile {
    static func folder(beside path: String) -> String {
        ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent("locks")
    }

    /// Opens (creating if needed) a lock file, mode 0600, after making sure its folder is a real
    /// directory owned by this process's user that nobody else can enter. Returns -1 with errno set.
    static func open(_ path: String) -> Int32 {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: (dir as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        if mkdir(dir, 0o700) != 0 && errno != EEXIST { return -1 }
        var st = stat()
        guard lstat(dir, &st) == 0 else { return -1 }
        guard st.st_mode & S_IFMT == S_IFDIR else { errno = ENOTDIR; return -1 }
        guard st.st_uid == geteuid() else { errno = EPERM; return -1 }
        if st.st_mode & 0o077 != 0, chmod(dir, 0o700) != 0 { return -1 }
        let fd = Darwin.open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return -1 }
        fchmod(fd, 0o600)
        return fd
    }
}

/// A lock the daemon holds for as long as it runs. `--verify-*` takes it too, without waiting, so a
/// supervised check never runs beside the daemon, even one that has stopped answering its socket.
enum ServiceLock {
    static let path = LockFile.folder(beside: WritePolicy.statePath) + "/helper-running.lock"

    /// Takes the lock without waiting. Returns the open descriptor (keep it open to hold the lock),
    /// or nil if another process holds it or it can't be opened.
    static func tryHold(path: String = ServiceLock.path) -> Int32? {
        let fd = LockFile.open(path)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return fd
    }

    static func release(_ fd: Int32) { flock(fd, LOCK_UN); close(fd) }

    enum Attempt: Equatable { case held(Int32), busy, unavailable(String) }

    /// Where helpers from before the `locks` folder hold this lock: beside the record.
    static let oldPath = (WritePolicy.statePath as NSString).deletingLastPathComponent + "/helper-running.lock"

    /// For `--verify-*` and `--reset`, which a person runs by hand, maybe while a helper from before the
    /// `locks` folder is still installed (it holds this lock under `oldPath` only): like `attempt`, but
    /// that helper running counts as busy too. When the old file is there and free, it is held as well
    /// (`oldFD`), so that helper can't start in the middle. The old file is never created, and a link there
    /// is never followed. The daemon never looks at the old name: anyone can hold a descriptor on that
    /// world-readable file (security audit H1), and launchd and the installer already keep a second
    /// daemon from running.
    static func attemptBesideOlderHelper(path: String = ServiceLock.path,
                                         oldPath: String = ServiceLock.oldPath) -> (Attempt, oldFD: Int32?) {
        let attempt = attempt(path: path)
        guard case .held(let fd) = attempt else { return (attempt, nil) }
        let old = open(oldPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard old >= 0 else { return (attempt, nil) }
        var st = stat()
        guard fstat(old, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { close(old); return (attempt, nil) }
        guard flock(old, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(old)
            if busy { release(fd); return (.busy, nil) }
            return (attempt, nil)
        }
        return (attempt, old)
    }

    /// Like `tryHold`, but tells "another process holds it" from "it couldn't be opened at all". The
    /// daemon stays off only in the first case; a broken lock file must not stop its start-up rollback.
    static func attempt(path: String = ServiceLock.path) -> Attempt {
        let fd = LockFile.open(path)
        guard fd >= 0 else { return .unavailable(String(cString: strerror(errno))) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let e = errno
            close(fd)
            return e == EWOULDBLOCK ? .busy : .unavailable(String(cString: strerror(e)))
        }
        return .held(fd)
    }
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
    /// What the probe found. A mechanism the start-up probe couldn't establish (its key failed to read
    /// for a reason other than "missing") is looked for again when a write needs it, and what is found
    /// is kept (`refreshProbe`). A mechanism once found is never dropped or swapped by a later probe.
    private(set) var probe: HardwareProbe
    /// Keys the start-up probe couldn't read (other than "not present"), with the error.
    let probeUnreadable: [String: String]
    private(set) var policy: WritePolicy
    private(set) var policyNote: String
    /// Where `reloadPolicy` reads the policy (the root-owned file; tests inject their own).
    var policyLoader: () -> (WritePolicy, String) = { PolicyLoader.load() }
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
         store: HelperStateStore, batteryPercent: @escaping () -> Int?, macOSLimit: MacOSLimitAccess? = nil,
         probeUnreadable: [String: String] = [:]) {
        self.smc = smc
        self.probe = probe
        self.probeUnreadable = probeUnreadable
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
        let outcome = HardwareProber.examine(smc: smc)
        let probe = outcome.probe
        let (policy, note) = PolicyLoader.load()
        let reader = BatteryReader(smc: smc, probe: probe)
        return SMCController(smc: smc, probe: probe, policy: policy, policyNote: note,
                             store: HelperStateStore(), batteryPercent: { reader.read()?.percent },
                             macOSLimit: LiveMacOSLimit(), probeUnreadable: outcome.unreadable)
    }

    /// What the hardware is taken to hold, given the record: anything still listed is still changed.
    private static func derive(from s: HelperState, previous: AppliedState) -> AppliedState {
        var c = AppliedState.safeDefault
        c.holdOnDisconnect = previous.holdOnDisconnect
        if s.dirty.contains(.adapter) { c.adapterEnabled = false }
        if s.dirty.contains(.inhibit) { c.allowCharging = false }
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
    private func record(_ m: Mechanism, dirty: Bool) throws {
        // Recorded before a real write: from now on it's a change Plateau made, not a guess.
        try mutate { if dirty { $0.dirty.insert(m); $0.assumed.remove(m) } else { $0.dirty.remove(m) } }
    }

    /// Writes a key and reads it back. Throws unless it reads back exactly as written.
    /// Writes and reads back. A write that reports an error but reads back as wanted counts as done
    /// (for example a switch-on when the key already reads "on"), so such a record can still clear.
    private func writeConfirmed(_ key: String, _ bytes: [UInt8]) throws {
        var failure: Error?
        do { try smc.write(key, bytes: bytes) } catch { failure = error }
        let got = try? smc.read(key).bytes
        if got == bytes { return }
        throw failure ?? HelperError.notConfirmed(key, got)
    }

    /// True only if every listed key is reported missing by the SMC itself (not some other error).
    private func definitelyAbsent(_ keys: [String]) -> Bool {
        keys.allSatisfy { key in
            do { _ = try smc.keyInfo(key); return false }
            catch SMC.SMCError.keyNotFound { return true }
            catch { return false }
        }
    }

    /// Engineer E5: the probe a write goes by. When the mechanism it needs is unknown but its keys aren't
    /// all definitely missing (one failed to read at start-up, say), the SMC is examined again and the
    /// result kept, so a key that was briefly unreadable doesn't refuse every later write until restart.
    /// Only gaps are filled: a mechanism already known stays as it is, whatever a passing error says now,
    /// so the charger can always be switched back on through the key that switched it off.
    @discardableResult
    func refreshProbe(why: String) -> HardwareProbe {
        let fresh = HardwareProber.examine(smc: smc).probe
        var p = probe
        if p.adapterControl == nil { p.adapterControl = fresh.adapterControl }
        if p.chargeInhibit == nil { p.chargeInhibit = fresh.chargeInhibit }
        for (key, entry) in fresh.keyReport where entry != "absent" { p.keyReport[key] = entry }
        if p != probe {
            var found: [String] = []
            if probe.adapterControl == nil, let m = p.adapterControl { found.append("adapter=\(m.rawValue)") }
            if probe.chargeInhibit == nil, let m = p.chargeInhibit { found.append("inhibit=\(m.rawValue)") }
            if !found.isEmpty { log("probe refreshed (\(why)): found \(found.joined(separator: " "))") }
            probe = p
        }
        return probe
    }

    private var adapterMethod: AdapterControlMethod? {
        if let m = probe.adapterControl { return m }
        guard !definitelyAbsent([SMCKeys.chie, SMCKeys.ch0i]) else { return nil }
        return refreshProbe(why: "charger key needed").adapterControl
    }

    private var inhibitMethod: ChargeInhibitMethod? {
        if let m = probe.chargeInhibit { return m }
        guard !definitelyAbsent([SMCKeys.chte, SMCKeys.ch0b, SMCKeys.ch0c]) else { return nil }
        return refreshProbe(why: "charge-inhibit key needed").chargeInhibit
    }

    /// `using` names a key found by a fresh probe; only a rollback passes one, and only to switch on.
    private func writeAdapter(enabled: Bool, using method: AdapterControlMethod? = nil) throws {
        guard let m = method ?? adapterMethod else { throw HelperError.unsupported("No adapter-control key on this Mac") }
        if !enabled {
            let p = batteryPercent()
            guard let p, p > HelperIPC.adapterOffFloorPercent else { throw HelperError.belowFloor(p) }
            try record(.adapter, dirty: true)              // persisted BEFORE the write
        }
        try writeConfirmed(m == .chie ? SMCKeys.chie : SMCKeys.ch0i, SMCKeys.adapterBytes(enabled: enabled, method: m))
        // Read back at "on": the record can go. If saving that fails, it stays listed and is retried.
        if enabled { try? record(.adapter, dirty: false) }
    }

    private func writeInhibit(_ inhibit: Bool, using method: ChargeInhibitMethod? = nil) throws {
        guard let m = method ?? inhibitMethod else { throw HelperError.unsupported("No charge-inhibit key on this Mac") }
        if inhibit { try record(.inhibit, dirty: true) }
        switch m {
        case .chte:
            let size = try smc.keyInfo(SMCKeys.chte).size
            try writeConfirmed(SMCKeys.chte, SMCKeys.inhibitBytes(inhibit, method: .chte, size: size))
        case .ch0bc:
            let b = SMCKeys.inhibitBytes(inhibit, method: .ch0bc, size: 1)
            try writeConfirmed(SMCKeys.ch0b, b)
            try writeConfirmed(SMCKeys.ch0c, b)
        }
        if !inhibit { try? record(.inhibit, dirty: false) }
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
    /// `changedElsewhere`, the record cleared, nothing written; with no written value on record, only
    /// over the exact 100% lift, else `changedElsewhere` with the record left as it is). For the
    /// put-back after Top up.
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
            // Nothing of Plateau's on record (undone, `--reset` mid-Top up, a lost record): put back only
            // over the exact 100% lift Top up sets; anything else there now is the person's choice, and
            // the record is left as it is for `--reset`.
            guard let written = state.macOSLimitWritten else {
                guard before == MCLValues(featureState: 1, limit: 100) else { throw HelperError.changedElsewhere }
                return try setMacOSLimit(percent, verifying: verifying)
            }
            if before != written {
                try? mutate { s in
                    s.dirty.remove(.macOSLimit)
                    s.macOSLimitOriginal = nil
                    s.macOSLimitWritten = nil
                }
                throw HelperError.changedElsewhere
            }
        }
        var wasRecorded = false
        var previousWritten: MCLValues?
        try mutate { s in
            wasRecorded = s.dirty.contains(.macOSLimit) && s.macOSLimitOriginal != nil
            previousWritten = s.macOSLimitWritten
            if !wasRecorded {
                s.macOSLimitOriginal = before
                s.dirty.insert(.macOSLimit)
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
        // Back to exactly what macOS had before Plateau's first change: nothing is left to put back, so
        // the record is cleared and --record says "none" (seen 2026-12-21: 85% and back to 80% left it set).
        if state.macOSLimitOriginal == want {
            try? mutate { s in
                s.dirty.remove(.macOSLimit)
                s.macOSLimitOriginal = nil
                s.macOSLimitWritten = nil
            }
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
                s.dirty.remove(.macOSLimit)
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
        guard state.dirty.contains(.macOSLimit) else { return nil }
        guard let macOSLimit else { return .failed }
        func clear() -> Bool {
            (try? mutate { s in
                s.dirty.remove(.macOSLimit)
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

    /// Reads the policy again, after the setup runner has switched a feature on or off. `keepingOff`:
    /// features whose check failed but whose switch-off couldn't be saved yet; off all the same.
    func reloadPolicy(keepingOff: Set<String> = []) {
        let note = policyNote
        (policy, policyNote) = policyLoader()
        if !keepingOff.isEmpty {
            for name in keepingOff { policy.setEnabled(name, false) }
            policyNote += " Off after a failed check, not saved yet: \(keepingOff.sorted().joined(separator: ", "))."
        }
        if policyNote != note { log("policy reloaded: \(policyNote)") }
    }

    /// Reads the rollback record again after another controller (a setup check's) may have changed it.
    func refreshFromRecord() {
        reload()
        current = Self.derive(from: state, previous: current)
    }

    /// What an open macOS-limit check found and must leave behind (call 3); nil when none is open.
    var checkRestore: MCLValues? { reload(); return state.checkRestore }

    /// Sets or clears the open check's restore. Throws if it can't be saved: the check must not write then.
    func setCheckRestore(_ values: MCLValues?) throws { try mutate { $0.checkRestore = values } }

    /// Puts back what an open check found if the preferences still hold Plateau's last write. A choice
    /// made elsewhere since wins: the check's restore is closed and nothing is written. Returns a log
    /// line, or nil when nothing was needed.
    private func reapplyCheckRestore() -> String? {
        reload()
        guard let mark = state.checkRestore, let macOSLimit else { return nil }
        let now = macOSLimit.read()
        if now == mark {
            try? mutate { $0.checkRestore = nil }   // already back: nothing left for the marker to do
            return nil
        }
        guard now == state.macOSLimitWritten else {
            try? mutate { $0.checkRestore = nil }
            return "a check's restore left alone: macOS's limit was changed elsewhere since"
        }
        do {
            try macOSLimit.write(mark)
            macOSLimit.notifyChanged()
        } catch { return "a check's restore NOT put back (\(error)): kept for the next try" }
        guard macOSLimit.read() == mark else { return "a check's restore NOT confirmed: kept for the next try" }
        try? mutate { s in
            s.checkRestore = nil
            if s.macOSLimitOriginal == mark {
                s.dirty.remove(.macOSLimit)
                s.macOSLimitOriginal = nil
                s.macOSLimitWritten = nil
            } else {
                s.macOSLimitWritten = mark
            }
        }
        return "macOS's limit put back to what an interrupted check found"
    }

    /// One step of following a limit check that ended before macOS took its restore (call 3): puts the
    /// preferences back if a marker is still open (as at start-up), then returns true once macOS reports
    /// what the preferences hold. Driven by the check's `.restoring` record, not by the marker, which
    /// closes as soon as the preferences read back.
    func followCheckRestore(readLimit: () -> SystemChargeLimit) -> Bool {
        if let line = reapplyCheckRestore() { log("check restore: \(line)") }
        guard let macOSLimit else { return true }
        guard state.checkRestore == nil else { return false }   // not back in the preferences yet
        let prefs = macOSLimit.read()
        let want = prefs.featureState == 1 ? prefs.limit : nil
        let reading = readLimit()
        return !reading.isUnknown && reading.effectiveLimit == want
    }

    /// True while Plateau has changed macOS's Charge Limit and not put it back.
    var macOSLimitChanged: Bool { state.dirty.contains(.macOSLimit) }

    /// The macOS-limit part of the record while Plateau holds a limit for the person: their own
    /// original and what Plateau last wrote. Nil when nothing is held.
    struct MacOSLimitHold: Equatable, Sendable {
        var original: MCLValues?
        var written: MCLValues?
    }

    var macOSLimitHold: MacOSLimitHold? {
        reload()
        guard state.dirty.contains(.macOSLimit) else { return nil }
        return MacOSLimitHold(original: state.macOSLimitOriginal, written: state.macOSLimitWritten)
    }

    /// For a check run while Plateau holds macOS's limit: writes back the values the check `found`,
    /// confirms them, and puts the record back to `hold`, so the person's original stays on record
    /// for a later put-back. If the write isn't confirmed the record stays as the check left it.
    func putBackMacOSLimit(_ found: MCLValues, keeping hold: MacOSLimitHold) -> MacOSLimitRestore {
        guard let macOSLimit else { return .failed }
        do {
            try macOSLimit.write(found)
            macOSLimit.notifyChanged()
        } catch { return .failed }
        guard macOSLimit.read() == found else { return .failed }
        let kept = (try? mutate { s in
            s.dirty.insert(.macOSLimit)
            s.macOSLimitOriginal = hold.original
            s.macOSLimitWritten = hold.written
        }) != nil
        return kept ? .restored : .failed
    }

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
        current.holdOnDisconnect = s.holdOnDisconnect
        return refused
    }

    /// Re-enables the adapter if the battery has reached the floor. Returns true if it acted.
    @discardableResult
    func enforceFloor(now: Date = Date()) -> Bool {
        guard !current.adapterEnabled else { floorFailures = 0; return false }
        if let p = batteryPercent(), p > HelperIPC.adapterOffFloorPercent { return false }
        do {
            try writeAdapter(enabled: true)
        } catch {
            floorFailures += 1
            // The watchdog retries every 15 s: log the first failure, then at most every 5 minutes.
            if floorFailures == 1 || lastFloorFailureLog.map({ now.timeIntervalSince($0) >= Self.floorFailureLogInterval }) ?? true {
                log("battery at the floor but the charger could NOT be re-enabled (try \(floorFailures)): \(error). Retrying every watchdog tick.")
                lastFloorFailureLog = now
            }
            return false
        }
        if floorFailures > 0 { log("charger re-enabled at the floor after \(floorFailures) failed tries") }
        floorFailures = 0
        lastFloorFailureLog = nil
        current.adapterEnabled = true
        return true
    }

    /// Failed floor re-enables since the last success, and when one was last logged.
    private(set) var floorFailures = 0
    private var lastFloorFailureLog: Date?
    static let floorFailureLogInterval: TimeInterval = 300

    /// Before system sleep: never leave the Mac draining on its charger while nothing can supervise it.
    /// Returns whether the charger is confirmed on afterwards (or had nothing to restore).
    @discardableResult
    func prepareForSleep() -> Bool {
        reload()
        if !current.adapterEnabled || state.dirty.contains(.adapter) {
            guard (try? writeAdapter(enabled: true)) != nil else { return false }
            current.adapterEnabled = true
        }
        return true
    }

    /// True when the record lists no change to the charger or to charging (macOS's
    /// limit aside): what SIGTERM and sleep must reach before giving up.
    var chargingAtDefaults: Bool {
        let dirty = store.read().state.dirty
        return !dirty.contains(.adapter) && !dirty.contains(.inhibit) && current.adapterEnabled && current.allowCharging
    }

    /// Keys that read as changed although the record lists nothing for them: for example a record
    /// deleted by hand while the charger was off. Reported only; nothing here writes without a record.
    func unrecordedChanges() -> [String] {
        var found: [String] = []
        let dirty = store.read().state.dirty
        // A charger key the start-up probe couldn't read looks like "this Mac has none": say so, or
        // --reset reports success while the charger could still be off.
        if probe.adapterControl == nil {
            for key in [SMCKeys.chie, SMCKeys.ch0i] {
                if let why = probeUnreadable[key] {
                    found.append("\(key) couldn't be read when the helper started (\(why)), so Plateau treats this Mac as having no charger control and can't tell whether the charger is on. Check it with --status, and see docs/SAFETY.md §5.")
                }
            }
        }
        if let m = probe.adapterControl, !dirty.contains(.adapter) {
            let key = m == .chie ? SMCKeys.chie : SMCKeys.ch0i
            let on = SMCKeys.adapterBytes(enabled: true, method: m)
            let got: [UInt8]
            do { got = try smc.read(key).bytes }
            catch {
                found.append("\(key) couldn't be read (\(error)), so whether another app changed it can't be told. Plateau won't touch it on its own; check it with --status, and see docs/SAFETY.md §5.")
                return found
            }
            if got != on {
                found.append("\(key) reads \(got.map { String(format: "%02x", $0) }.joined(separator: " ")), not its default \(on.map { String(format: "%02x", $0) }.joined(separator: " ")), and the rollback record lists no change: Plateau won't touch it on its own. Check that no other battery app is running; to restore it see docs/SAFETY.md §5.")
            }
        }
        return found
    }

    /// Restores every mechanism recorded as changed. Always permitted, whatever the policy says,
    /// because it only ever moves back to the Mac's default. Afterwards `current` is what the record
    /// says: a restore that didn't read back stays listed (and changed) and is retried by the next
    /// rollback, request, floor check or sleep.
    ///
    /// macOS's Charge Limit is a lasting setting, like the one in System Settings, not a temporary
    /// override: start-up, the watchdog, sleep and the app's own reset leave it alone. Only an explicit
    /// `--reset` (which uninstalling runs) or the app's "restore" request puts it back.
    ///
    /// `clearingGuesses` is for the explicit `--reset` only (E14): an entry listed only because the record
    /// was unreadable, whose key can't be found even on a fresh probe, is cleared there so the reset (and
    /// uninstalling) can finish. Everywhere else such an entry stays listed and is retried, because the
    /// key may read again later and the guess may be true (a charger left off).
    @discardableResult
    func rollBack(why: String, includingMacOSLimit: Bool = false, clearingGuesses: Bool = false) -> [String] {
        var restored: [String] = []
        // What this process itself switched, whatever the record says now: another process (--reset)
        // may have cleared the record between this one's recording a change and making it.
        let heldOff = (adapter: !current.adapterEnabled, inhibit: !current.allowCharging)
        reload()   // another process (e.g. --verify-*) may have recorded changes
        let recordWasCorrupt = recordWasUnreadable
        var dirty = state.dirty
        if heldOff.adapter && probe.adapterControl != nil { dirty.insert(.adapter) }
        if heldOff.inhibit && probe.chargeInhibit != nil { dirty.insert(.inhibit) }
        // A mechanism listed for a key this Mac doesn't have can't have been written (e.g. a corrupt
        // record, which is read as "everything may be dirty"). Clear it, or --reset could never succeed.
        // Only when the SMC itself says every candidate key is missing: a passing error during the probe
        // must not erase a real record.
        let checks: [(Mechanism, Bool, [String])] = [(.adapter, probe.adapterControl != nil, [SMCKeys.chie, SMCKeys.ch0i]),
                                                     (.inhibit, probe.chargeInhibit != nil, [SMCKeys.chte, SMCKeys.ch0b, SMCKeys.ch0c])]
        for (m, present, keys) in checks where dirty.contains(m) && !present {
            guard definitelyAbsent(keys) else {
                dirty.remove(m)
                // The key couldn't be read when the helper started. Probe again: if it reads now, restore
                // through it (this path only ever switches back on). What it finds is kept (E5), so later
                // writes, the floor and sleep use the same key instead of refusing until a restart.
                let fresh = refreshProbe(why: "rollback")
                do {
                    if m == .adapter, let fm = fresh.adapterControl {
                        try writeAdapter(enabled: true, using: fm); restored.append("adapter re-enabled (key found on a fresh probe)"); continue
                    }
                    if m == .inhibit, let fm = fresh.chargeInhibit {
                        try writeInhibit(false, using: fm); restored.append("charging allowed (key found on a fresh probe)"); continue
                    }
                } catch {
                    log("\(m) found on a fresh probe but NOT restored: \(error). Left on record for the next try")
                    continue
                }
                // E14: listed only because an unreadable record was read as "may be changed", and no usable
                // key turns up. Nothing says Plateau ever wrote it, and nothing here could restore it, so
                // keeping it would block --reset (and uninstalling) forever. Only an explicit --reset clears
                // it: the service keeps it listed and retries, in case the key reads again and the guess was
                // right. A real entry always stays.
                if clearingGuesses && state.assumed.contains(m) {
                    if (try? record(m, dirty: false)) != nil {
                        restored.append("\(m): listed only because the record was unreadable, and no usable key was found: record cleared")
                    } else {
                        log("\(m): listed only because the record was unreadable, but the record couldn't be saved: still listed")
                    }
                    continue
                }
                log("\(m) is recorded as changed but its key couldn't be read just now: left on record for the next try")
                continue
            }
            dirty.remove(m)
            if (try? record(m, dirty: false)) != nil {
                restored.append("\(m): no such key on this Mac, record cleared")
            } else {
                log("\(m): no such key on this Mac, but the record couldn't be saved: still listed")
            }
        }
        var stillOff = (adapter: false, inhibit: false)
        if dirty.contains(.adapter) {
            do { try writeAdapter(enabled: true); restored.append("adapter re-enabled") }
            catch { log("adapter NOT re-enabled: \(error)"); stillOff.adapter = true }
        }
        if dirty.contains(.inhibit) {
            do { try writeInhibit(false); restored.append("charging allowed") }
            catch { log("charging NOT allowed again: \(error)"); stillOff.inhibit = true }
        }
        if why == "startup", let line = reapplyCheckRestore() { restored.append(line) }
        if includingMacOSLimit, dirty.contains(.macOSLimit) {
            restored.append((restoreMacOSLimit() ?? .failed).logLine)
        }
        if includingMacOSLimit, state.checkRestore != nil { try? mutate { $0.checkRestore = nil } }
        reload()
        if recordWasCorrupt {
            let copy = FileManager.default.fileExists(atPath: store.corruptCopyPath)
                ? "a copy is kept at \(store.corruptCopyPath)" : "no copy of it could be kept"
            restored.append("rollback record unreadable (\(copy)): charger defaults restored; if Plateau had changed macOS's Charge Limit, check it in System Settings")
        }
        current = Self.derive(from: state, previous: current)
        // A restore that failed keeps counting as "off" here even if the record no longer lists it
        // (cleared by another process), so every later rollback, floor check and sleep tries again.
        if stillOff.adapter { current.adapterEnabled = false }
        if stillOff.inhibit { current.allowCharging = false }
        if !restored.isEmpty { log("rollback (\(why)): \(restored.joined(separator: ", "))") }
        if !state.dirty.isEmpty { log("rollback (\(why)) incomplete: still recorded as changed: \(state.dirty.sorted().joined(separator: ", "))") }
        return restored
    }

    /// Where the controller's own log lines go (stderr, so the launchd log, by default; tests capture them).
    var logSink: (String) -> Void = { fputs("[plateau-helper] \($0)\n", stderr) }
    /// The clock for holding back repeated log lines (tests set it).
    var clock: () -> Date = Date.init
    private var repeats = RepeatLimiter()
    private func log(_ s: String) { if let line = repeats.admit(s, now: clock()) { logSink(line) } }

    /// True if the on-disk record lists any mechanism Plateau changed and hasn't restored.
    var hasOutstandingChanges: Bool { !store.read().state.dirty.isEmpty }

    /// The mechanisms the on-disk record still lists.
    var outstandingChanges: [String] { store.read().state.dirty.sorted() }

    /// The same, optionally without `macoslimit`: a limit Plateau holds for the person is its normal
    /// state, not a leftover, so the setup checks run alongside it (call 1).
    func outstandingChanges(ignoringMacOSLimit: Bool) -> [String] {
        outstandingChanges.filter { !(ignoringMacOSLimit && $0 == Mechanism.macOSLimit.rawValue) }
    }

    /// Clears a mechanism's record once its key has been read back at the default value. Returns
    /// false if the record couldn't be saved (it then stays listed, and the next rollback clears it).
    @discardableResult
    func confirmRestored(_ m: Mechanism) -> Bool {
        let saved = (try? record(m, dirty: false)) != nil
        current = Self.derive(from: state, previous: current)
        return saved
    }

    /// Used by --verify-*: records a mechanism as dirty before a supervised write.
    func recordForVerification(_ m: Mechanism) throws { try record(m, dirty: true) }
}
