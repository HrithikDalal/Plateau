import Foundation

/// Power by component (CPU, GPU, ANE), read by the helper from `powermetrics` (protocol 3). Only while
/// the helper's policy allows it (`powerMetrics`, off by default). No views yet: the UI sets `wanted`
/// while it shows the breakdown, and reads `currentPowerSample`.
struct PowerBreakdownState: Equatable {
    /// Something on screen shows the breakdown: ask for it on each tick (rate-limited).
    var wanted = false
    /// The helper's latest sample, as last received.
    var sample: PowerSample?
    /// When it was received (the app's clock).
    var receivedAt: Date?
    var lastRequest = Date.distantPast
    var inFlight = false
    /// Why the last request gave nothing (refused, no answer), if it didn't.
    var lastError: String?
}

extension AppModel {
    /// The helper is asked at most this often (it runs powermetrics at most every 10 s itself).
    static let powerSampleInterval: TimeInterval = 10
    /// A sample older than this (its age at the helper plus the time since it arrived) isn't shown.
    static let powerSampleMaxAge: TimeInterval = 60

    /// The helper may be asked: normal mode, the real battery, the helper connected and its policy on.
    var canSamplePower: Bool { launchMode == .normal && !simulation && helper == .connected && policy.powerMetrics }

    /// The latest sample, while it may be asked for and isn't stale; nil otherwise.
    var currentPowerSample: PowerSample? {
        guard canSamplePower, let s = powerBreakdown.sample, let at = powerBreakdown.receivedAt else { return nil }
        let age = s.ageSeconds + max(0, currentDate().timeIntervalSince(at))
        return age <= Self.powerSampleMaxAge ? s : nil
    }

    /// Asks the helper for its latest power sample: only when allowed, at most every
    /// `powerSampleInterval`, one at a time. Returns whether a request went out. A failed request is
    /// noted here only: the connection's own polls decide whether the helper is reachable.
    @discardableResult
    func requestPowerSample() -> Bool {
        let now = currentDate()
        guard canSamplePower else { return false }
        guard !powerBreakdown.inFlight,
              now.timeIntervalSince(powerBreakdown.lastRequest) >= Self.powerSampleInterval || now < powerBreakdown.lastRequest
        else { return false }
        powerBreakdown.lastRequest = now
        powerBreakdown.inFlight = true
        helperSend(HelperRequest(command: .powerSample)) { [weak self] result in
            guard let self else { return }
            self.powerBreakdown.inFlight = false
            switch result {
            case .success(let r) where r.ok:
                self.powerBreakdown.sample = r.powerSample
                self.powerBreakdown.receivedAt = self.currentDate()
                self.powerBreakdown.lastError = r.powerSample == nil ? "No sample yet" : nil
            case .success(let r):
                self.powerBreakdown.sample = nil
                self.powerBreakdown.lastError = r.error ?? "The helper refused"
            case .failure(let e):
                self.powerBreakdown.lastError = "\(e)"
            }
        }
        return true
    }
}

extension AppModel {
    /// The line under Overview's power flow: how its numbers are made, and where power by component
    /// stands (shown, waiting for a sample, or why not).
    var powerFlowFootnote: String {
        let draw = probe.systemPowerKey != nil || simulation ? "comes from a read-only sensor" : "is estimated"
        let base = "Battery power is voltage times current. The Mac's draw \(draw)."
        if currentPowerSample != nil { return base + " CPU, GPU and Neural Engine power come from powermetrics, through the helper, about every 10 seconds." }
        if simulation { return base + " Power by component isn't part of the simulator." }
        if canSamplePower {
            if let why = powerBreakdown.lastError, why != "No sample yet" { return base + " Power by component: \(why)." }
            return base + " Power by component: waiting for the helper's first sample."
        }
        if helper == .connected && !policy.powerMetrics {
            return base + " Power by component is off until a supervised check of powermetrics on this Mac."
        }
        return base + " Power by component needs the helper."
    }
}

/// Watts for the power-by-component rows: one decimal below 10 W, whole watts above.
enum PowerBreakdownFormat {
    static func watts(_ mW: Double) -> String {
        mW >= 10_000 ? String(format: "%.0f W", mW / 1000) : String(format: "%.1f W", mW / 1000)
    }
}
