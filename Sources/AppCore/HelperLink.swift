import Foundation

/// The app's side of its conversation with the root helper, with no I/O: what to send and when, and
/// what the helper's replies mean. AppModel does the sending; tests drive this with their own clock.
public struct HelperLink: Equatable, Sendable {
    /// The app re-sends its state at least this often, well inside the helper's 90 s heartbeat timeout.
    public static let heartbeatInterval: TimeInterval = 30
    public static let notInstalledNote = "Helper not installed: Plateau changes nothing on this Mac."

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
    /// macOS's Charge Limit preferences from the last reply that carried them, kept through a dropped
    /// reply: only the helper can read them. Nil: never heard, or there's no helper to hear them from.
    public private(set) var macOSLimitPrefs: MCLValues?
    /// Counts the replies that carried them, so the app can tell a report made after its last request.
    public private(set) var macOSLimitPrefsCount = 0
    /// The first of those replies that carried the values held now.
    public private(set) var macOSLimitPrefsSince = 0
    /// The source tree the connected helper was built from (nil: not connected, or it didn't say).
    public private(set) var helperBuild: String?
    /// The helper's own probe, from its last reply (nil: it didn't send one).
    private var helperProbe: HardwareProbe?
    /// The helper's probe while it's connected, else nil.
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

    /// Whether to ask for the helper's status now: every 30 s, or 5 s after a failed request. Sooner, a
    /// hung helper would collect a queue of requests; later, one dropped reply could run past the
    /// helper's 90 s heartbeat timeout, and the charger would come back on mid-discharge.
    public func statusPollDue(lastCheck: Date, now: Date) -> Bool {
        // The wall clock was set back: without this nothing would be due until it
        // caught up again, and the heartbeat would stop.
        if now < lastCheck { return true }
        if case .error = connection { return now.timeIntervalSince(lastCheck) >= Self.retryInterval }
        return now.timeIntervalSince(lastCheck) > Self.heartbeatInterval
    }

    /// What the periodic check (`statusPollDue`) sends. Normally a status poll. In a link error the helper
    /// may still be acting, with only its replies lost, so the retry is an `apply`: it counts as the
    /// heartbeat and carries a Stop, which would otherwise wait for the helper's 90 s timeout.
    ///
    /// It repeats the last state sent while connected and takes one change from `wanted`: the charger
    /// coming back on. The app's state of the moment isn't used: a failed reply disables the policy, and
    /// rules worked out without it could switch the charger off unasked. With nothing sent while
    /// connected, it stays a status poll.
    public mutating func pollRequest(wanted: AppliedState?, now: Date) -> HelperRequest {
        // Another protocol version: one reset, the only request a helper of another version honours, so
        // a charger it holds off for an app that no longer matches comes back on.
        if case .incompatible = connection, !resetSentWhileIncompatible {
            resetSentWhileIncompatible = true
            return HelperRequest(command: .reset)
        }
        guard case .error = connection, let wanted, var base = connectedState else { return HelperRequest(command: .status) }
        // The charger coming back on is decided before the bound below: a Stop
        // pressed late in an outage goes at once, not when the helper's watchdog gets round to it. It is
        // sent once (connectedState then has the charger on), so it can't keep the watchdog away for good.
        let releasing = wanted.adapterEnabled && !base.adapterEnabled
        // Each retry counts as contact, so repeating a state for good would keep
        // the helper's watchdog from ever restoring the defaults. Past its timeout with no reply,
        // only status polls go (they don't count), and the watchdog does what it's for.
        let withinBound = now >= lastReplyAt && now.timeIntervalSince(lastReplyAt) <= HelperIPC.heartbeatTimeout
        guard withinBound || releasing else { return HelperRequest(command: .status) }
        if releasing {
            base.adapterEnabled = true
            connectedState = base
        }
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
        if let prefs = r.macOSLimitPrefs {
            macOSLimitPrefsCount += 1
            if prefs != macOSLimitPrefs { macOSLimitPrefsSince = macOSLimitPrefsCount }
            macOSLimitPrefs = prefs
        }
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
        loseHelper(.incompatible(helperVersion), note: "Helper from another version of Plateau: it changes nothing until it's updated.")
    }

    /// The socket isn't there at all: the helper is not installed (or not running).
    public mutating func markNotInstalled() {
        loseHelper(.notInstalled, note: Self.notInstalledNote)
    }

    /// No helper to work with: nothing it said or was sent counts any more.
    private mutating func loseHelper(_ now: HelperConnection, note: String) {
        known = true
        connection = now
        policy = .disabled
        policyNote = note
        lastSent = nil
        connectedState = nil
        confirmedOff = false
        helperProbe = nil
        macOSLimitPrefs = nil
    }

    /// Whether Plateau has the charger switched off right now, as far as the helper last confirmed.
    /// Expires when the helper's watchdog would have switched it back on without hearing from the app.
    public func chargerHeldOff(now: Date) -> Bool {
        // A clock set back doesn't stretch it.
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
        connectedState = nil   // a retry later must not repeat what was handed back
    }

    /// Forces the next `stateToSend` to send, whatever changed.
    public mutating func forgetLastSent() { lastSent = nil }
}
