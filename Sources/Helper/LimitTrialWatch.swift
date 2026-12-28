import Foundation

/// macOS's Charge Limit on trial (`WritePolicy.Trial`): it's on before its check has passed on this Mac
/// and macOS build, and this decides from ordinary use whether macOS keeps it. Pure decisions: the
/// service takes a look once a minute, with the charger connected, and nothing is changed to find out.
///
/// Kept: macOS lists the limit in the preferences, and the battery stops charging at it. On a first setup
/// macOS must also have taken a limit Plateau changed, since holding one set in System Settings says
/// nothing about Plateau's writes. After a macOS update the earlier pass stands for that.
///
/// Not kept: macOS goes on listing another limit, or charges well past the limit it lists, twice. Once
/// proves nothing: macOS does it by itself every few weeks for a full charge (`MacOSFullChargeWatch`).
final class LimitTrialWatch {
    enum Verdict: Equatable { case watching, kept(String), notKept(String) }

    struct Look {
        /// The limit in macOS's preferences; nil while it's off.
        var limitOn: Int?
        var reported: SystemChargeLimit
        var percent: Int
        var amperageMA: Int
        /// The charger's input in watts, read only where the battery's current alone doesn't tell.
        var inputW: () -> Double?
        var at: Date
    }

    static let lookSeconds: TimeInterval = 60
    /// Looks further apart than this (sleep, a changed clock) don't add up to one stretch.
    static let longestGap: TimeInterval = 180
    static let restSeconds: TimeInterval = 300
    /// After the battery's percent changed or charging stopped, when macOS takes a new limit. It took
    /// up to 9 minutes on a busy Mac (2026-12-28).
    static let notListedSeconds: TimeInterval = 900
    static let pastLimitSeconds: TimeInterval = 600
    static let pastLimitPoints = 3

    private let needsChange: Bool
    private var limit: Int?
    private var lastLook: Date?
    /// A limit Plateau wrote over another, until macOS lists it.
    private var written: Int?
    private var changeTaken = false
    private var restSince: Date?
    private var rested: Int?
    private var unlisted: (percent: Int, since: Date?)?
    private var pastSince: Date?
    /// This stretch past the limit is already in `timesPast`; the next one starts once the battery is back at it.
    private var pastCounted = false
    private var timesPast = 0
    /// What was seen, for the record.
    private(set) var lines: [String] = []

    init(needsChange: Bool) { self.needsChange = needsChange }

    /// Plateau wrote `percent` where the preferences held another limit, or none.
    func wrote(_ percent: Int) { written = percent < 100 ? percent : nil }

    /// Unplugged, or the charger is switched off: macOS's limit isn't at work, so no stretch goes on.
    func cannotSee() { forgetStretches() }

    private func forgetStretches() { restSince = nil; unlisted = nil; pastSince = nil }

    func look(_ l: Look) -> Verdict {
        if l.reported.isUnknown { return .watching }
        if let last = lastLook, !(0...Self.longestGap).contains(l.at.timeIntervalSince(last)) { forgetStretches() }
        lastLook = l.at
        // Off, or lifted to 100% for a Top up or calibration: nothing to keep.
        guard let on = l.limitOn, on < 100 else { forgetStretches(); limit = nil; return .watching }
        if on != limit { forgetStretches(); limit = on; rested = nil }
        let stopped = MacOSLimitVerification.chargingStopped(l.amperageMA, inputW: l.inputW)

        guard l.reported.lists(on) else {
            restSince = nil
            pastSince = nil
            var u = unlisted ?? (l.percent, nil)
            if u.since == nil, l.percent != u.percent || stopped { u.since = l.at }
            unlisted = u
            if let since = u.since, l.at.timeIntervalSince(since) >= Self.notListedSeconds {
                return .notKept("the limit is set to \(on)%, but macOS reports \(l.reported.effectiveLimit.map { "\($0)%" } ?? "none")")
            }
            return .watching
        }
        unlisted = nil
        if written == on { written = nil; changeTaken = true; note("macOS took the \(on)% Plateau set") }

        if l.percent <= on { pastCounted = false }
        if l.amperageMA >= MacOSLimitVerification.chargingMA, l.percent >= on + Self.pastLimitPoints {
            let since = pastSince ?? l.at
            pastSince = since
            if !pastCounted, l.at.timeIntervalSince(since) >= Self.pastLimitSeconds {
                pastCounted = true
                timesPast += 1
                note("charging at \(l.percent)% with the limit at \(on)%")
                if timesPast >= 2 { return .notKept("macOS charged past the \(on)% limit twice") }
            }
        } else { pastSince = nil }

        // At 100% the battery stops because it's full.
        if stopped, l.percent >= on - MacOSLimitVerification.underLimit, l.percent < 100 {
            let since = restSince ?? l.at
            restSince = since
            if rested == nil, l.at.timeIntervalSince(since) >= Self.restSeconds {
                rested = on
                note("not charging at \(l.percent)% with the charger connected and the limit at \(on)%")
            }
        } else { restSince = nil }

        guard rested != nil, changeTaken || !needsChange else { return .watching }
        return .kept(changeTaken ? "macOS took a limit Plateau set, and held \(on)% in ordinary use"
                                 : "macOS held \(on)% in ordinary use after a macOS update")
    }

    private func note(_ s: String) { if lines.count < 50 { lines.append(s) } }
}

extension SystemChargeLimit {
    /// Whether an active entry names `percent`, whatever else macOS lists beside it.
    func lists(_ percent: Int) -> Bool {
        guard case .limits(let entries) = reading else { return false }
        return entries.contains { $0.isActive && $0.soc == percent }
    }
}
