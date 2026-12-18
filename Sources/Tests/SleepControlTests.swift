import Foundation
import Testing

/// Keep-awake timing and wording. Pure logic: no power assertion is created here.
@Suite("Sleep Control")
struct SleepControlTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func timedHoldEndsExactlyOnTime() {
        var c = SleepControl()
        c.start(.minutes30, now: t0)
        #expect(c.isOn && c.assertion == .system)
        #expect(c.remaining(now: t0) == 1800)
        let ended1 = c.expire(now: t0.addingTimeInterval(1799))
        #expect(!ended1)
        #expect(c.isOn)
        let ended2 = c.expire(now: t0.addingTimeInterval(1800))
        #expect(ended2)
        #expect(!c.isOn && c.assertion == .none && c.endsAt == nil)
        let ended3 = c.expire(now: t0.addingTimeInterval(1801))
        #expect(!ended3, "reports the end once")
    }

    @Test func untilTurnedOffNeverExpires() {
        var c = SleepControl()
        c.start(.untilTurnedOff, now: t0)
        let ended4 = c.expire(now: t0.addingTimeInterval(30 * 86_400))
        #expect(!ended4)
        #expect(c.remaining(now: t0) == nil)
        #expect(c.status(now: t0) == "Awake until turned off")
        c.stop()
        #expect(c.assertion == .none && c.status(now: t0) == "Off")
    }

    @Test func displayOptionChangesTheAssertionOnlyWhileOn() {
        var c = SleepControl()
        c.keepDisplayOn = true
        #expect(c.assertion == .none)
        c.start(.hour1, now: t0)
        #expect(c.assertion == .display)
        c.keepDisplayOn = false
        #expect(c.assertion == .system)
    }

    @Test func restartingReplacesTheEndTime() {
        var c = SleepControl()
        c.start(.hours3, now: t0)
        c.start(.minutes30, now: t0.addingTimeInterval(600))
        #expect(c.endsAt == t0.addingTimeInterval(600 + 1800))
    }

    @Test func statusWording() {
        var c = SleepControl()
        c.start(.hours3, now: t0)
        #expect(c.status(now: t0) == "Awake, 3 h left")
        #expect(c.status(now: t0.addingTimeInterval(5400)) == "Awake, 1 h 30 min left")
        #expect(c.status(now: t0.addingTimeInterval(3 * 3600 - 20)) == "Awake, 1 min left")
    }

    @Test func linkMinutesMapToDurations() {
        #expect(SleepControl.Duration(minutes: 30) == .minutes30)
        #expect(SleepControl.Duration(minutes: 60) == .hour1)
        #expect(SleepControl.Duration(minutes: 180) == .hours3)
        #expect(SleepControl.Duration(minutes: 45) == nil)
    }
}
