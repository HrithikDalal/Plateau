import Foundation

public enum HelperConnection: Equatable, Sendable {
    case notInstalled
    case connected
    case error(String)
    /// The installed helper speaks another protocol version (nil: unknown). Nothing is sent to it.
    case incompatible(Int?)

    public var label: String {
        switch self {
        case .notInstalled: return "Helper not installed"
        case .connected: return "Helper connected"
        case .error(let e): return e
        case .incompatible(let v):
            return "The installed helper (protocol \(v.map(String.init) ?? "unknown")) doesn't match this app (protocol \(HelperIPC.protocolVersion)). Reinstall the helper from the same build."
        }
    }
}

/// The app's side of its conversation with the root helper, with no I/O: what to send and when, and
/// what the helper's replies mean. AppModel does the sending; tests drive this with their own clock.
public struct HelperLink: Equatable, Sendable {
    /// The app re-sends its state at least this often, well inside the helper's 90 s heartbeat timeout.
    public static let heartbeatInterval: TimeInterval = 30
    public static let notInstalledNote = "Helper not installed: all hardware writes disabled."

    public private(set) var connection: HelperConnection = .notInstalled
    /// Whether the one reset for the current mismatch has gone (see `pollRequest`).
    public private(set) var resetSentWhileIncompatible = false
    /// Something is known about the helper: it replied, failed, or isn't there. Until then `connection`
    /// is only the starting value, and isn't a state to compare later ones with.
    public private(set) var known = false
    public private(set) var policy: WritePolicy = .disabled
    public private(set) var policyNote = HelperLink.notInstalledNote
    /// The helper has changed macOS's Charge Limit and not put it back (from its last reply).
    public private(set) var macOSLimitChanged = false
    /// The source tree the connected helper was built from (nil: not connected, or it didn't say).
    public private(set) var helperBuild: String?
    /// The helper's own probe, from its last reply (nil: it didn't send one).
    private var helperProbe: HardwareProbe?
    /// The helper's probe while it's connected (architect 8), else nil.
    public var probeFromHelper: HardwareProbe? { connection == .connected ? helperProbe : nil }
    private var lastSent: AppliedState?
    private var lastSentAt = Date.distantPast
    /// The last state sent while connected: what a retry repeats while the link is in error.
    private var connectedState: AppliedState?
    /// The helper's last reply said the charger is switched off, and when that reply came.
    private var confirmedOff = false
    private var confirmedAt = Date.distantPast
    /// When the last reply came: the retry repeats a state only while the helper's watchdog would still
    /// be waiting for the app (see `pollRequest`).
    private var lastReplyAt = Date.distantPast

    public init() {}

    /// After a failed request, the status is asked for again at most this often.
    public static let retryInterval: TimeInterval = 5

    /// Whether to ask the helper for its status now. Every 30 s while all is well; after a failed
    /// request, at the next tick at least 5 s on, so one dropped reply can't run past the helper's 90 s
    /// heartbeat timeout (at a 20 s update interval, waiting 30 s more for the poll could, and the
    /// charger would come back on mid-discharge). The 5 s keeps a hung helper from collecting a queue of
    /// requests (each can take 2 s to time out; ticks can come every 2 s, or 0.35 s after a change).
    public func statusPollDue(lastCheck: Date, now: Date) -> Bool {
        // The wall clock was set back (engineer r1 minor 4): without this nothing would be due until it
        // caught up again, and the heartbeat would stop.
        if now < lastCheck { return true }
        if case .error = connection { return now.timeIntervalSince(lastCheck) >= Self.retryInterval }
        return now.timeIntervalSince(lastCheck) > Self.heartbeatInterval
    }

    /// What the periodic check (`statusPollDue`) sends. Normally a status poll. While the link is in
    /// error (a request failed or timed out; not "not installed", not another protocol), the retry
    /// carries an instruction: `apply`. A reply that never reaches the app doesn't mean the helper didn't
    /// act, so with only status polls neither a Stop nor a discharge's heartbeat would reach it until the
    /// link recovered, and the helper's 90 s timeout would be what switched the charger back on. One
    /// request per retry slot (every `retryInterval`): it counts as the heartbeat, and `stateToSend` waits
    /// until a reply says the link is back.
    ///
    /// What it carries is NOT the app's state of the moment: a failed reply disables the policy, and the
    /// rules then compute a state as if nothing were allowed (a different limit, no heat or sailing
    /// pause), which could switch the charger off unasked or release a pause. The retry repeats the last
    /// state sent while connected, and the only change it takes from `wanted` is the charger coming back
    /// on (a Stop, the end of a discharge): never switched off anew, never a pause released, nothing else.
    /// With nothing sent while connected, it stays a status poll.
    public mutating func pollRequest(wanted: AppliedState?, now: Date) -> HelperRequest {
        // Another protocol version: one reset, the only request a helper of another version honours, so
        // a pause it holds for an app that no longer matches is released (architect r1 minor 3).
        if case .incompatible = connection, !resetSentWhileIncompatible {
            resetSentWhileIncompatible = true
            return HelperRequest(command: .reset)
        }
        guard case .error = connection, let wanted, var base = connectedState else { return HelperRequest(command: .status) }
        // The charger coming back on is decided before the bound below (architect r3 minor 1): a Stop
        // pressed late in an outage goes at once, not when the helper's watchdog gets round to it. It is
        // sent once (connectedState then has the charger on), so it can't keep the watchdog away for good.
        let releasing = wanted.adapterEnabled && !base.adapterEnabled
        // Engineer r2 MAJOR: each retry counts as contact, so repeating a state for good would keep
        // the helper's watchdog from ever restoring the defaults. Past its timeout with no reply,
        // only status polls go (they don't count), and the watchdog does what it's for.
        let withinBound = now >= lastReplyAt && now.timeIntervalSince(lastReplyAt) <= HelperIPC.heartbeatTimeout
        guard withinBound || releasing else { return HelperRequest(command: .status) }
        if releasing {
            base.adapterEnabled = true
            // The pause came with the charger-off state (a discharge): it goes with it, or charging would
            // stay paused below the limit for as long as the retries last.
            base.allowCharging = true
            connectedState = base
        }
        // Engineer r3 MAJOR: a retry never asks the helper to keep the state after the app goes. The app
        // hasn't quit, it can't be heard; with "Keep the limit after quitting" on, a held pause would
        // otherwise outlast the retries, below the limit, for as long as the outage lasts.
        base.holdOnDisconnect = false
        lastSent = base
        lastSentAt = now
        return HelperRequest(command: .apply, state: base)
    }

    /// The state to send now, or nil. Sends on any change, and at least every `heartbeatInterval`
    /// so the helper's watchdog never mistakes a steady state for a vanished app.
    public mutating func stateToSend(_ state: AppliedState, now: Date) -> AppliedState? {
        guard connection == .connected else { return nil }
        guard state != lastSent || now.timeIntervalSince(lastSentAt) >= Self.heartbeatInterval || now < lastSentAt else { return nil }
        lastSent = state
        lastSentAt = now
        connectedState = state
        return state
    }

    /// Takes in a reply. Returns the helper's error message, if it reported one.
    @discardableResult
    public mutating func absorb(_ r: HelperResponse, now: Date) -> String? {
        known = true
        guard r.protocolVersion == HelperIPC.protocolVersion else {
            markIncompatible(r.protocolVersion)
            return connection.label
        }
        connection = .connected
        lastReplyAt = now
        resetSentWhileIncompatible = false
        if let applied = r.applied {
            confirmedOff = !applied.adapterEnabled
            confirmedAt = now
        }
        // A reply without a policy (refused caller, no SMC) leaves nothing enabled: never a stale one.
        policy = r.policy ?? .disabled
        if let note = r.policyNote { policyNote = note }
        helperBuild = r.helperBuild
        if let p = r.probe { helperProbe = p }
        if let changed = r.macOSLimitChanged { macOSLimitChanged = changed }
        return r.ok ? nil : r.error
    }

    /// The helper couldn't be reached. Writes count as disabled, and the next reply re-sends everything.
    /// A confirmed "charger off" is kept until the helper's own watchdog would have restored it (see
    /// `chargerHeldOff(now:)`): one dropped reply must not read as the user pulling the plug.
    public mutating func absorbFailure(_ description: String, notInstalled: Bool) {
        known = true
        connection = notInstalled ? .notInstalled : .error(description)
        policy = .disabled
        if notInstalled { policyNote = Self.notInstalledNote }
        lastSent = nil
    }

    /// The helper answered in another protocol version: writes count as disabled until it's reinstalled.
    public mutating func markIncompatible(_ helperVersion: Int?) {
        known = true
        connection = .incompatible(helperVersion)
        policy = .disabled
        policyNote = "Helper version mismatch: all hardware writes disabled."
        lastSent = nil
        connectedState = nil
        confirmedOff = false
        helperProbe = nil
    }

    /// The socket isn't there at all: the helper is not installed (or not running).
    public mutating func markNotInstalled() {
        known = true
        connection = .notInstalled
        policy = .disabled
        policyNote = Self.notInstalledNote
        lastSent = nil
        connectedState = nil
        confirmedOff = false
        helperProbe = nil
    }

    /// Whether Plateau has the charger switched off right now, as far as the helper last confirmed.
    /// Expires when the helper's watchdog would have switched it back on without hearing from the app.
    public func chargerHeldOff(now: Date) -> Bool {
        // A clock set back doesn't stretch it (engineer r2 minor 4).
        confirmedOff && now >= confirmedAt && now.timeIntervalSince(confirmedAt) < HelperIPC.heartbeatTimeout
    }

    /// Call after the pre-sleep tick: the helper switches the charger on before the Mac sleeps.
    public mutating func willSleep() {
        confirmedOff = false
        lastSent = nil
    }

    /// After wake nothing is assumed: the next reply says what the helper holds.
    public mutating func didWake() {
        confirmedOff = false
        lastSent = nil
    }

    /// Leaving real control (switching to the simulator): the app has asked the helper to reset.
    public mutating func handBack() {
        confirmedOff = false
        lastSent = nil
        connectedState = nil   // engineer r2 minor 3: a retry later must not repeat what was handed back
    }

    /// Forces the next `stateToSend` to send, whatever changed.
    public mutating func forgetLastSent() { lastSent = nil }
}
