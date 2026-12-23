import Foundation
import Testing

// The one decision behind every temporary change of macOS's limit (MacOSLimitLift.swift): the record and
// what the preferences hold, against what's wanted.

@Suite("macOS's limit changed for a while: the decision")
struct MacOSLimitMoveTests {
    private func on(_ limit: Int) -> MCLValues { MCLValues(featureState: 1, limit: limit) }
    private func off(_ limit: Int?) -> MCLValues { MCLValues(featureState: 2, limit: limit) }
    private func record(_ yours: Int, sent: Int?, before: Int? = nil) -> ChargeController {
        var c = ChargeController()
        c.macOSLimitLiftedFrom = yours; c.macOSLimitLiftedTo = sent; c.macOSLimitLiftedBefore = before
        return c
    }
    private func expect(_ c: ChargeController, _ yours: Int?, _ sent: Int?, _ before: Int?, _ at: SourceLocation = #_sourceLocation) {
        #expect(c.macOSLimitLiftedFrom == yours && c.macOSLimitLiftedTo == sent && c.macOSLimitLiftedBefore == before, sourceLocation: at)
    }

    @Test func aChangeStartsFromWhatThePreferencesHold() {
        var c = ChargeController()
        #expect(c.reconcileMacOSLimit(wanted: 61, prefs: on(80)) == .send(61, over: 80))
        expect(c, 80, 61, 80)
        #expect(!c.holdLanded(at: 61), "sent, not known to be there")
        #expect(c.reconcileMacOSLimit(wanted: 61, prefs: on(61)) == .none)
        expect(c, 80, 61, nil)
        #expect(c.holdLanded(at: 61))
        #expect(c.reconcileMacOSLimit(wanted: nil, prefs: on(61)) == .send(80, over: 61))
        expect(c, 80, 80, 61)
        #expect(c.reconcileMacOSLimit(wanted: nil, prefs: on(80)) == .finished)
        expect(c, nil, nil, nil)
    }

    @Test func nothingIsSentWhereTheLimitAlreadyDoesIt() {
        var c = ChargeController()
        #expect(c.reconcileMacOSLimit(wanted: nil, prefs: on(80)) == .none)
        #expect(c.reconcileMacOSLimit(wanted: 61, prefs: on(61)) == .none, "a pause only lowers")
        #expect(c.reconcileMacOSLimit(wanted: 61, prefs: on(55)) == .none)
        #expect(c.reconcileMacOSLimit(wanted: 100, prefs: on(100)) == .none)
        #expect(c.reconcileMacOSLimit(wanted: 100, prefs: off(80)) == .limitOff)
        expect(c, nil, nil, nil)
    }

    /// Nobody knows whether a request without an answer was carried out: both cases go on from here.
    @Test func aRequestWithoutAnAnswerIsSettledByTheNextReport() {
        for landed in [true, false] {
            var c = record(80, sent: 61, before: 80)
            #expect(c.reconcileMacOSLimit(wanted: nil, prefs: on(landed ? 61 : 80)) == (landed ? .send(80, over: 61) : .finished))
            c = record(80, sent: 61, before: 80)
            #expect(c.reconcileMacOSLimit(wanted: 61, prefs: on(landed ? 61 : 80)) == (landed ? .none : .send(61, over: 80)))
            c = record(80, sent: 80, before: 61)
            #expect(c.reconcileMacOSLimit(wanted: nil, prefs: on(landed ? 80 : 61)) == (landed ? .finished : .send(80, over: 61)))
        }
    }

    @Test func oneTemporaryLimitFollowsAnother() {
        var c = record(80, sent: 100)
        #expect(c.reconcileMacOSLimit(wanted: 91, prefs: on(100)) == .send(91, over: 100))
        expect(c, 80, 91, 100)
        #expect(c.reconcileMacOSLimit(wanted: 100, prefs: on(91)) == .send(100, over: 91))
        expect(c, 80, 100, 91)
    }

    @Test func aLimitSomebodyElseSetStays() {
        for (sent, before) in [(61, nil), (80, 61), (100, 61)] as [(Int, Int?)] {
            for wanted in [nil, 61, 100] as [Int?] {
                var c = record(80, sent: sent, before: before)
                #expect(c.reconcileMacOSLimit(wanted: wanted, prefs: on(95)) == .changedElsewhere(now: 95, yours: 80))
                expect(c, nil, nil, nil)
            }
        }
        var c = record(80, sent: 61)
        #expect(c.reconcileMacOSLimit(wanted: 61, prefs: on(80)) == .changedElsewhere(now: 80, yours: 80), "set back by hand: the pause is over")
        c = record(80, sent: 61)
        #expect(c.reconcileMacOSLimit(wanted: nil, prefs: MCLValues(featureState: nil, limit: nil)) == .changedElsewhere(now: nil, yours: 80))
    }

    /// The first change found another value than it was to replace: that one is the person's.
    @Test func aStartThatMissedBeginsAgainFromTheNewLimit() {
        var c = record(80, sent: 61, before: 80)
        #expect(c.reconcileMacOSLimit(wanted: 61, prefs: on(90)) == .send(61, over: 90))
        expect(c, 90, 61, 90)
        c = record(80, sent: 61, before: 80)
        #expect(c.reconcileMacOSLimit(wanted: nil, prefs: on(90)) == .none)
        expect(c, nil, nil, nil)
    }

    @Test func whileTheLimitIsOffTheRecordWaits() {
        var c = record(80, sent: 61)
        for wanted in [nil, 61] as [Int?] {
            #expect(c.reconcileMacOSLimit(wanted: wanted, prefs: off(61)) == .limitOff)
            expect(c, 80, 61, nil)
        }
        #expect(c.reconcileMacOSLimit(wanted: nil, prefs: on(61)) == .send(80, over: 61), "on again")
        c = record(80, sent: 80, before: 61)
        #expect(c.reconcileMacOSLimit(wanted: nil, prefs: off(80)) == .finished, "your number is back; that it's off is your choice")
    }

    /// Saved by 0.2.0: only what to put back, always over 100%.
    @Test func aRecordFromBeforePausesMeans100() {
        var c = record(80, sent: nil)
        #expect(c.macOSLimitLikelyNow() == 100)
        #expect(c.reconcileMacOSLimit(wanted: nil, prefs: on(100)) == .send(80, over: 100))
    }

    @Test func theLikelyValueFollowsTheLastRequest() {
        #expect(ChargeController().macOSLimitLikelyNow() == nil)
        #expect(record(80, sent: 61, before: 80).macOSLimitLikelyNow() == 61)
        #expect(record(80, sent: 80, before: 61).macOSLimitLikelyNow() == 61, "a put-back that may not have arrived")
    }
}
