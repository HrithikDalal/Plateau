import Foundation

// macOS's Charge Limit changed for a while: up to 100% for Top up and calibration, down to the charge for
// a pause. What to do next is decided here, from what the preferences hold (the helper says so in every
// reply) and never from what an earlier request was assumed to have done: a request whose answer got lost
// may have been carried out or not, and the next reply tells.

/// The next step for a temporary change of macOS's limit.
public enum MacOSLimitMove: Equatable, Sendable {
    /// Nothing to send: the temporary limit is in place, or none is wanted.
    case none
    /// Set the limit to the first value, only over the second.
    case send(Int, over: Int)
    /// The person's limit is back and the record is cleared.
    case finished
    /// The limit is one Plateau never set: somebody chose it meanwhile. It stays, and the record is cleared.
    case changedElsewhere(now: Int?, yours: Int)
    /// macOS's limit is off: Charge to Full Now, or 100% in System Settings. Nothing is sent: Plateau can't
    /// switch it off again afterwards. macOS leaves it off (SAFETY §1a), so the person sets a limit again; a
    /// record stays in case the limit does come on with the temporary value.
    case limitOff
}

extension ChargeController {
    /// Plateau's temporary limit is known to be in the preferences, as far as the last reply said.
    public func holdLanded(at hold: Int) -> Bool {
        macOSLimitLiftedFrom != nil && macOSLimitLiftedTo == hold && macOSLimitLiftedBefore == nil
    }

    /// Compares the record with what the preferences hold and moves it one step towards `wanted`: the
    /// temporary limit needed now, or nil for the person's own. The record is changed before anything is
    /// sent, so whatever happens to the request, the next reply finds its value named here.
    /// Call it only with preferences read after the last request was answered or given up.
    public mutating func reconcileMacOSLimit(wanted: Int?, prefs: MCLValues) -> MacOSLimitMove {
        guard let yours = macOSLimitLiftedFrom else {
            guard let wanted else { return .none }
            guard let now = prefs.limitOn else { return .limitOff }
            // A pause during a Top up can sit above the limit that is there.
            guard wanted < now || (wanted > now && (wanted == 100 || topUpActive)) else { return .none }
            return record(yours: now, send: wanted, over: now)
        }
        let known = [macOSLimitLiftedTo ?? 100, macOSLimitLiftedBefore]
        guard let now = prefs.limitOn else {
            if wanted == nil, prefs.limit == yours { clearRecord(); return .finished }
            if let limit = prefs.limit, known.contains(limit) || limit == yours { return .limitOff }
            clearRecord()
            return .changedElsewhere(now: nil, yours: yours)
        }
        let target = wanted ?? yours
        if wanted == nil, now == yours {
            clearRecord()
            return .finished
        }
        if now == yours, macOSLimitLiftedTo == nil, let wanted {
            // Saved by 0.2.0, which kept only the limit to put back and closed before it changed anything.
            return record(yours: yours, send: wanted, over: now)
        }
        guard known.contains(now) else {
            // The first change never found the value it was to replace: nothing of Plateau's was ever there,
            // so the limit that is there now is simply the one to start from.
            let neverLanded = macOSLimitLiftedBefore == yours
            clearRecord()
            return neverLanded ? reconcileMacOSLimit(wanted: wanted, prefs: prefs) : .changedElsewhere(now: now, yours: yours)
        }
        if now == target {
            macOSLimitLiftedTo = target
            macOSLimitLiftedBefore = nil
            return .none
        }
        return record(yours: yours, send: target, over: now)
    }

    /// The value a request made without a fresh report should replace: what was sent last, or what was
    /// there before it when that request already asked for the same (`wanted`, or nil for the person's own).
    public func macOSLimitLikelyNow(wanted: Int? = nil) -> Int? {
        guard let yours = macOSLimitLiftedFrom else { return nil }
        let sent = macOSLimitLiftedTo ?? 100
        return sent == wanted ?? yours ? macOSLimitLiftedBefore ?? sent : sent
    }

    /// The last request had no answer, so either of two values may be there, neither of them the person's.
    /// Asking for another one now would forget one of the two, and it would then pass for the person's choice.
    public func macOSLimitUnsure(before wanted: Int?) -> Bool {
        guard let yours = macOSLimitLiftedFrom, let before = macOSLimitLiftedBefore, before != yours else { return false }
        return (wanted ?? yours) != macOSLimitLiftedTo
    }

    /// Another limit is there than the one Plateau set, but the person has since chosen `yours` in Plateau:
    /// that limit is replaced like a temporary one.
    public mutating func replaceLimit(_ now: Int, with yours: Int) {
        macOSLimitLiftedFrom = yours
        macOSLimitLiftedTo = now
        macOSLimitLiftedBefore = nil
    }

    /// The last request never reached the helper, so what was there before it still is.
    public mutating func forgetUnsentLimitChange() {
        guard let before = macOSLimitLiftedBefore else { return }
        if before == macOSLimitLiftedFrom { clearRecord() } else {
            macOSLimitLiftedTo = before
            macOSLimitLiftedBefore = nil
        }
    }

    private mutating func record(yours: Int, send value: Int, over now: Int) -> MacOSLimitMove {
        macOSLimitLiftedFrom = yours
        macOSLimitLiftedTo = value
        macOSLimitLiftedBefore = now
        return .send(value, over: now)
    }

    /// Forgets the temporary change: the person's limit is back, or a newer one is there.
    public mutating func clearRecord() {
        macOSLimitLiftedFrom = nil
        macOSLimitLiftedTo = nil
        macOSLimitLiftedBefore = nil
    }
}
