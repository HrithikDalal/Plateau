import Foundation
import Darwin

enum HelperError: Error, CustomStringConvertible, Equatable {
    case unsupported(String)
    case forbidden
    case belowFloor(Int?)
    case stateNotRecorded(String)

    var description: String {
        switch self {
        case .unsupported(let s): return s
        case .forbidden: return "Caller is not an administrator"
        case .belowFloor(let p):
            return "Refusing to run from battery on the charger at \(p.map { "\($0)%" } ?? "an unknown level") (floor \(HelperIPC.adapterOffFloorPercent)%)"
        case .stateNotRecorded(let why): return "Could not record the change for rollback, so it wasn't made: \(why)"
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
        guard stat(path, &st) == 0 else { return WritePolicy.load(data: nil, ownerUID: nil, mode: nil) }
        let data = FileManager.default.contents(atPath: path)
        return WritePolicy.load(data: data, ownerUID: st.st_uid, mode: UInt16(st.st_mode & 0o7777))
    }
}

/// Crash-safe record of what Plateau has changed, so rollback restores exactly that.
struct HelperState: Codable, Equatable {
    /// Mechanisms currently holding a non-default value: "adapter", "inhibit", "led", "macoslimit".
    var dirty: Set<String> = []
    /// LED byte read before Plateau first wrote the LED.
    var ledOriginal: UInt8?
    /// macOS's charge-limit preferences as they were before Plateau first changed them.
    var macOSLimitOriginal: MCLValues?
    /// What Plateau last wrote there (recorded before the write). A later restore leaves the
    /// preferences alone if they no longer hold this: someone has chosen a newer limit since.
    var macOSLimitWritten: MCLValues?
}

/// Where the state lives. Injectable so tests can use a temp directory.
struct HelperStateStore {
    var path: String = WritePolicy.statePath
    /// In production the file must be root-owned; a tampered file is not trusted for `ledOriginal`.
    var requireRootOwner = true

    /// Returns the state and whether its contents can be trusted for values written back to hardware.
    func load() -> (HelperState, trusted: Bool) {
        guard let d = FileManager.default.contents(atPath: path) else { return (HelperState(), true) }
        guard let s = try? JSONDecoder().decode(HelperState.self, from: d) else {
            // Unreadable record: assume everything may be dirty. Rolling back only ever writes defaults.
            return (HelperState(dirty: ["adapter", "inhibit"], ledOriginal: nil), false)
        }
        return (s, FileTrust.isTrusted(path, requireRoot: requireRootOwner))
    }

    func save(_ s: HelperState) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let data = try JSONEncoder().encode(s)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        chmod(path, 0o644)
    }
}

/// Applies an `AppliedState` to the SMC, restricted by the probe, the write policy and the battery floor.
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
    private var stateTrusted: Bool

    init(smc: SMCAccess, probe: HardwareProbe, policy: WritePolicy, policyNote: String,
         store: HelperStateStore, batteryPercent: @escaping () -> Int?, macOSLimit: MacOSLimitAccess? = nil) {
        self.smc = smc
        self.probe = probe
        self.policy = policy
        self.policyNote = policyNote
        self.store = store
        self.batteryPercent = batteryPercent
        self.macOSLimit = macOSLimit
        (state, stateTrusted) = store.load()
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

    /// Records a mechanism as dirty/clean. Throws if it can't be persisted; callers must not write then.
    private func record(_ m: String, dirty: Bool) throws {
        var next = state
        if dirty { next.dirty.insert(m) } else { next.dirty.remove(m) }
        do { try store.save(next) } catch { throw HelperError.stateNotRecorded("\(error)") }
        state = next
    }

    private func writeAdapter(enabled: Bool) throws {
        guard let m = probe.adapterControl else { throw HelperError.unsupported("No adapter-control key on this Mac") }
        if !enabled {
            let p = batteryPercent()
            guard let p, p > HelperIPC.adapterOffFloorPercent else { throw HelperError.belowFloor(p) }
            try record("adapter", dirty: true)              // persisted BEFORE the write
        }
        try smc.write(m == .chie ? SMCKeys.chie : SMCKeys.ch0i, bytes: SMCKeys.adapterBytes(enabled: enabled, method: m))
        if enabled { try? record("adapter", dirty: false) }
    }

    private func writeInhibit(_ inhibit: Bool) throws {
        guard let m = probe.chargeInhibit else { throw HelperError.unsupported("No charge-inhibit key on this Mac") }
        if inhibit { try record("inhibit", dirty: true) }
        switch m {
        case .chte:
            let size = try smc.keyInfo(SMCKeys.chte).size
            try smc.write(SMCKeys.chte, bytes: SMCKeys.inhibitBytes(inhibit, method: .chte, size: size))
        case .ch0bc:
            let b = SMCKeys.inhibitBytes(inhibit, method: .ch0bc, size: 1)
            try smc.write(SMCKeys.ch0b, bytes: b)
            try smc.write(SMCKeys.ch0c, bytes: b)
        }
        if !inhibit { try? record("inhibit", dirty: false) }
    }

    private func writeLED(_ led: LEDState) throws {
        guard probe.magsafeLED else { throw HelperError.unsupported("No MagSafe LED key on this Mac") }
        if led == .system {
            // Only write back a byte we recorded ourselves in a trusted file.
            if let original = state.ledOriginal, stateTrusted {
                try smc.write(SMCKeys.aclc, bytes: [original])
            }
            try? record("led", dirty: false)
        } else {
            if state.ledOriginal == nil {
                var next = state
                next.ledOriginal = try smc.read(SMCKeys.aclc).bytes.first
                do { try store.save(next) } catch { throw HelperError.stateNotRecorded("\(error)") }
                state = next
                stateTrusted = true
            }
            try record("led", dirty: true)
            try smc.write(SMCKeys.aclc, bytes: [SMCKeys.ledByte(led)])
        }
    }

    // MARK: macOS's Charge Limit

    /// Sets macOS's own Charge Limit. The values before Plateau's first change are recorded (and
    /// persisted) before anything is written, and the write is read back before it counts.
    /// `verifying`: the supervised `--verify-macos-limit` check, which runs before the policy allows it.
    func setMacOSLimit(_ percent: Int, verifying: Bool = false) throws {
        guard policy.macOSChargeLimit || verifying else { throw HelperError.unsupported("Setting macOS's Charge Limit is disabled in the write policy") }
        guard MCLValues.allowedRange.contains(percent) else {
            throw HelperError.unsupported("macOS's Charge Limit can only be set between \(MCLValues.allowedRange.lowerBound)% and \(MCLValues.allowedRange.upperBound)%")
        }
        guard let macOSLimit else { throw HelperError.unsupported("macOS's charge-limit preferences aren't available") }
        let want = MCLValues(featureState: 1, limit: percent)
        var next = state
        if !state.dirty.contains("macoslimit") {
            next.macOSLimitOriginal = macOSLimit.read()
            next.dirty.insert("macoslimit")
        }
        next.macOSLimitWritten = want
        do { try store.save(next) } catch { throw HelperError.stateNotRecorded("\(error)") }
        state = next
        stateTrusted = true
        try macOSLimit.write(want)
        macOSLimit.notifyChanged()
        let got = macOSLimit.read()
        guard got == want else { throw MacOSLimitError.notConfirmed(got) }
    }

    /// Puts macOS's charge-limit preferences back exactly as recorded before Plateau's first change.
    /// Only a value recorded by this helper in a trusted file is written back; otherwise the
    /// preferences are left alone and the record is cleared. Unless `force`, they're also left alone
    /// (record cleared) when they no longer hold what Plateau last wrote: a newer choice, made in
    /// System Settings or by another app, wins. `force` is for undoing Plateau's own just-made change.
    /// Returns a line for the log, or nil if nothing was restored and the record is kept.
    @discardableResult
    func restoreMacOSLimit(force: Bool = false) -> String? {
        (state, stateTrusted) = store.load()
        guard state.dirty.contains("macoslimit") else { return nil }
        guard let macOSLimit else { return nil }
        guard stateTrusted, let original = state.macOSLimitOriginal else {
            try? record("macoslimit", dirty: false)
            return "macOS charge limit record untrusted or missing: left as is"
        }
        if !force, let written = state.macOSLimitWritten, macOSLimit.read() != written {
            var next = state
            next.dirty.remove("macoslimit")
            next.macOSLimitOriginal = nil
            next.macOSLimitWritten = nil
            guard (try? store.save(next)) != nil else { return nil }
            state = next
            return "macOS charge limit changed since Plateau set it: left as is"
        }
        do {
            try macOSLimit.write(original)
            macOSLimit.notifyChanged()
        } catch { return nil }
        guard macOSLimit.read() == original else { return nil }
        var next = state
        next.dirty.remove("macoslimit")
        next.macOSLimitOriginal = nil
        next.macOSLimitWritten = nil
        guard (try? store.save(next)) != nil else { return nil }
        state = next
        return "macOS charge limit restored"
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
        if !current.adapterEnabled || state.dirty.contains("adapter") {
            if (try? writeAdapter(enabled: true)) != nil { current.adapterEnabled = true }
        }
    }

    /// Restores every mechanism recorded as changed. Always permitted, whatever the policy says,
    /// because it only ever moves back to the Mac's default.
    ///
    /// macOS's Charge Limit is a lasting setting, like the one in System Settings, not a temporary
    /// override: start-up, the watchdog, sleep and the app's own reset leave it alone. Only an explicit
    /// `--reset` (which uninstalling runs) or the app's "restore" request puts it back.
    @discardableResult
    func rollBack(why: String, includingMacOSLimit: Bool = false) -> [String] {
        var restored: [String] = []
        (state, stateTrusted) = store.load()   // another process (e.g. --verify-*) may have recorded changes
        var dirty = state.dirty
        // A mechanism listed for a key this Mac doesn't have can't have been written (e.g. a corrupt
        // record, which is read as "everything may be dirty"). Clear it, or --reset could never succeed.
        for (m, present) in [("adapter", probe.adapterControl != nil), ("inhibit", probe.chargeInhibit != nil),
                             ("led", probe.magsafeLED)] where dirty.contains(m) && !present {
            try? record(m, dirty: false)
            dirty.remove(m)
            restored.append("\(m): no such key on this Mac, record cleared")
        }
        if dirty.contains("adapter") { if (try? writeAdapter(enabled: true)) != nil { restored.append("adapter re-enabled") } }
        if dirty.contains("inhibit") { if (try? writeInhibit(false)) != nil { restored.append("charging allowed") } }
        if dirty.contains("led") {
            if (try? writeLED(.system)) != nil {
                restored.append(stateTrusted && state.ledOriginal != nil ? "LED restored" : "LED record untrusted or missing: left as is")
            }
        }
        if includingMacOSLimit, dirty.contains("macoslimit") {
            restored.append(restoreMacOSLimit() ?? "macOS charge limit NOT restored")
        }
        current = .safeDefault
        if !restored.isEmpty { fputs("[plateau-helper] rollback (\(why)): \(restored.joined(separator: ", "))\n", stderr) }
        return restored
    }

    /// True if the on-disk record lists any mechanism Plateau changed and hasn't restored.
    var hasOutstandingChanges: Bool { !store.load().0.dirty.isEmpty }

    /// Clears a mechanism's record once its key has been read back at the default value.
    func confirmRestored(_ m: String) { try? record(m, dirty: false) }

    /// Used by --verify-*: records a mechanism as dirty before a supervised write.
    func recordForVerification(_ m: String) throws { try record(m, dirty: true) }

    var recordedLEDOriginal: UInt8? { state.ledOriginal }
    func recordLEDOriginalIfNeeded() throws {
        guard state.ledOriginal == nil else { return }
        var next = state
        next.ledOriginal = try smc.read(SMCKeys.aclc).bytes.first
        try store.save(next)
        state = next
        stateTrusted = true
    }
}
