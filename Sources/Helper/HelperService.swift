import Foundation

/// The daemon's decisions, without sockets, signals, `exit`, IOKit registration or `pmset`, so tests
/// can drive every path against a fake SMC. Not thread-safe: the daemon calls it from one serial queue.
final class HelperService {
    let controller: SMCController?
    /// What the app last asked for (before the policy). The watchdog falls back from this.
    private(set) var requested = AppliedState.safeDefault
    /// Contact from the app in control (or from any app while none is). Feeds the watchdog.
    private(set) var lastContact: Date
    /// The user whose app holds a non-default state in force. With fast user switching, another
    /// user's copy of Plateau may read status or reset to defaults, but not change the hardware,
    /// until the holder's app goes quiet past the heartbeat timeout.
    private(set) var holder: UInt32?
    /// Runs `pmset -a lowpowermode <0|1>` and returns its exit status. Injected: tests never reach pmset.
    private let setLowPowerMode: (Bool) throws -> Int32
    private let log: (String) -> Void

    init(controller: SMCController?, now: Date,
         setLowPowerMode: @escaping (Bool) throws -> Int32,
         log: @escaping (String) -> Void = { _ in }) {
        self.controller = controller
        self.lastContact = now
        self.setLowPowerMode = setLowPowerMode
        self.log = log
    }

    /// At start-up: never inherit a changed state across a crash, restart or reboot.
    func start() {
        guard let controller else { log("SMC unavailable"); return }
        controller.rollBack(why: "startup")
        log("started; \(controller.policyNote) probe: inhibit=\(controller.probe.chargeInhibit?.rawValue ?? "none") adapter=\(controller.probe.adapterControl?.rawValue ?? "none") led=\(controller.probe.magsafeLED)")
    }

    private func restore(_ state: AppliedState, why: String) {
        guard let controller else { return }
        if state == .safeDefault { controller.rollBack(why: why); return }
        do { try controller.apply(state); log("fallback applied (\(why))") } catch {
            log("fallback failed (\(why)): \(error); rolling back")
            controller.rollBack(why: why)
        }
    }

    // MARK: Requests

    static let otherUserInControl = "Another user's Plateau is controlling the battery right now."

    /// `uid` is the caller's user ID from the socket (nil when unknown, as in single-user tests).
    func process(_ req: HelperRequest, from uid: UInt32? = nil, now: Date) -> HelperResponse {
        // A holder whose app went quiet past the heartbeat timeout loses control, and what it held is
        // undone first, exactly as the watchdog would: another user's request must never quietly
        // inherit, or keep alive, a state nobody is supervising.
        if holder != nil, now.timeIntervalSince(lastContact) > HelperIPC.heartbeatTimeout { heartbeatLost() }
        // While someone holds control, a caller who isn't them (or can't be identified) is "another user".
        let isOtherUser = holder != nil && holder != uid
        if !isOtherUser { lastContact = now }
        guard let controller else { return HelperResponse(ok: false, error: "SMC unavailable") }
        func reply(ok: Bool = true, error: String? = nil, refused: [String]? = nil) -> HelperResponse {
            HelperResponse(ok: ok, error: error, probe: controller.probe, applied: controller.current,
                           policy: controller.policy, policyNote: controller.policyNote, refused: refused,
                           macOSLimitChanged: controller.macOSLimitChanged)
        }
        switch req.command {
        case .status:
            return reply()
        case .reset:
            // Always allowed, from anyone: it only moves back to the Mac's defaults.
            requested = .safeDefault
            holder = nil
            restore(.safeDefault, why: "requested")
            return reply()
        case .apply:
            guard let state = req.state else { return reply(ok: false, error: "Missing state") }
            if isOtherUser { return reply(ok: false, error: Self.otherUserInControl) }
            do {
                let refused = try controller.apply(state)
                requested = state
                holder = controller.current == .safeDefault ? nil : uid
                return reply(refused: refused)
            } catch {
                // Back to defaults, and forget the request so the watchdog doesn't re-apply it.
                requested = .safeDefault
                holder = nil
                controller.rollBack(why: "apply failed")
                return reply(ok: false, error: "\(error)")
            }
        case .setLowPowerMode:
            guard controller.policy.lowPowerMode else { return reply(ok: false, error: "Low Power Mode changes are disabled in the write policy") }
            if isOtherUser { return reply(ok: false, error: Self.otherUserInControl) }
            guard let on = req.lowPowerMode else { return reply(ok: false, error: "Missing value") }
            do {
                let status = try setLowPowerMode(on)
                return status == 0 ? reply() : reply(ok: false, error: "pmset exited \(status)")
            } catch {
                return reply(ok: false, error: "\(error)")
            }
        case .setMacOSLimit:
            if isOtherUser { return reply(ok: false, error: Self.otherUserInControl) }
            guard let percent = req.macOSLimit else { return reply(ok: false, error: "Missing value") }
            do {
                try controller.setMacOSLimit(percent)
                log("macOS charge limit set to \(percent)%")
                return reply()
            } catch {
                // A failed or unconfirmed write is put back straight away, not left half-applied.
                let undo = controller.restoreMacOSLimit(force: true)
                log("setting macOS charge limit failed: \(error); \(undo ?? "nothing to restore")")
                return reply(ok: false, error: "\(error)")
            }
        case .restoreMacOSLimit:
            if isOtherUser { return reply(ok: false, error: Self.otherUserInControl) }
            guard controller.macOSLimitChanged else { return reply() }
            switch controller.restoreMacOSLimit() {
            case "macOS charge limit restored"?: return reply()
            case let line? where !controller.macOSLimitChanged:
                return reply(ok: false, error: "Left as is: \(line.replacingOccurrences(of: "macOS charge limit ", with: ""))")
            default:
                return reply(ok: false, error: "macOS's Charge Limit couldn't be put back; the record is kept for --reset")
            }
        }
    }

    // MARK: Watchdog (every 15 s in the daemon)

    enum WatchdogAction: Equatable { case none, floor, heartbeatLost }

    @discardableResult
    func watchdogTick(now: Date) -> [WatchdogAction] {
        guard let controller else { return [] }
        var acted: [WatchdogAction] = []
        if controller.enforceFloor() {
            log("battery reached the floor: adapter re-enabled")
            acted.append(.floor)
        }
        if now.timeIntervalSince(lastContact) > HelperIPC.heartbeatTimeout, heartbeatLost() {
            acted.append(.heartbeatLost)
        }
        return acted
    }

    /// The app in control went quiet: fall back to what it asked for on disconnect. Returns true if
    /// that changed anything.
    @discardableResult
    private func heartbeatLost() -> Bool {
        holder = nil
        guard let controller else { return false }
        let fallback = requested.afterDisconnect
        guard controller.current != fallback, controller.current != controller.policy.permit(fallback).0 else { return false }
        requested = fallback
        restore(fallback, why: "app heartbeat lost")
        return true
    }

    // MARK: Sleep and shutdown

    /// Before system sleep: nothing can supervise a discharge while the Mac is asleep.
    func willSleep() { controller?.prepareForSleep() }

    /// SIGTERM/SIGINT/SIGHUP (launchd stop, uninstall): restore every default before exiting.
    func terminate(why: String) {
        requested = .safeDefault
        holder = nil
        restore(.safeDefault, why: why)
    }
}
