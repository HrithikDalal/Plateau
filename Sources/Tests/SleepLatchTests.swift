import Foundation
import Testing

/// Engineer E6: a "going to sleep" latch in the helper. Between macOS's "will sleep" and "has powered on"
/// no request may switch the charger off: an `apply` queued behind the sleep notification used to be
/// honoured, undoing the switch-on just made, with nothing awake to supervise the discharge.
@Suite("Helper sleep latch: nothing switches the charger off on the way to sleep")
struct SleepLatchTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-sleep-\(UUID().uuidString)").path
    let discharge = AppliedState(allowCharging: true, adapterEnabled: false)

    func make(_ smc: FakeSMC, policy: WritePolicy = WritePolicy(adapterControl: true)) -> HelperService {
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: policy, policyNote: "test",
                                store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false),
                                batteryPercent: { 80 })
        return HelperService(controller: ctl, now: t0, setLowPowerMode: { _, _ in Issue.record("pmset must not run"); return 1 })
    }

    @Test func anApplyQueuedBehindWillSleepCantSwitchTheChargerOff() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        #expect(s.process(HelperRequest(command: .apply, state: discharge), now: t0).applied?.adapterEnabled == false)
        #expect(s.systemWillSleep(now: t0 + 1))
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        // The app's last re-send, sent before sleep, handled after the notification.
        let r = s.process(HelperRequest(command: .apply, state: discharge), now: t0 + 1.2)
        #expect(r.ok, "the rest of the request still applies")
        #expect(r.applied?.adapterEnabled == true && r.refused?.contains(HelperService.goingToSleep) == true)
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && smc.writes.filter { $0.bytes == [0x08] }.count == 1)
        // Awake again: the app's next request may switch it off.
        s.systemHasPoweredOn()
        #expect(s.process(HelperRequest(command: .apply, state: discharge), now: t0 + 3600).applied?.adapterEnabled == false)
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
    }

    /// An apply arriving while latched runs the sleep preparation again: a charger the notification
    /// couldn't switch on (a write that failed then) is switched on by the next request.
    @Test func anApplyWhileLatchedRetriesTheSleepPreparation() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        _ = s.process(HelperRequest(command: .apply, state: discharge), now: t0)
        smc.failingKeys = ["CHIE"]
        #expect(!s.systemWillSleep(now: t0 + 1), "the notification couldn't confirm the charger on")
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        smc.failingKeys = []
        _ = s.process(HelperRequest(command: .apply, state: discharge), now: t0 + 2)
        #expect(smc.keys["CHIE"]!.bytes == [0x00], "the queued discharge request ended with the charger on")
    }

    /// The preparation runs from the record, not only from what this request changes: a charger another
    /// Plateau process recorded as off (a supervised check, say) is switched on by any request while latched.
    @Test func anApplyWhileLatchedSwitchesOnWhatTheRecordListsToo() throws {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        s.systemWillSleep(now: t0)
        let other = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: WritePolicy(adapterControl: true),
                                  policyNote: "", store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false),
                                  batteryPercent: { 80 })
        try other.apply(AppliedState(adapterEnabled: false))
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        _ = s.process(HelperRequest(command: .apply, state: .safeDefault), now: t0 + 1)
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
    }

    /// Only "will sleep" latches. Idle sleep's "can I sleep?" may still be refused by another process,
    /// and then no powered-on message follows: a latch there could hold for minutes for nothing.
    @Test func theIdleSleepQuestionDoesntLatch() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        _ = s.process(HelperRequest(command: .apply, state: discharge), now: t0)
        #expect(s.willSleep())
        #expect(!s.sleepLatched(now: t0 + 1))
        #expect(s.process(HelperRequest(command: .apply, state: discharge), now: t0 + 2).applied?.adapterEnabled == false)
    }

    /// The powered-on message lets go at once, well inside the timeout: a short sleep doesn't hold the
    /// discharge back for the rest of the 300 s.
    @Test func poweredOnLetsGoBeforeTheTimeout() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        s.systemWillSleep(now: t0)
        #expect(s.process(HelperRequest(command: .apply, state: discharge), now: t0 + 5).applied?.adapterEnabled == true)
        s.systemHasPoweredOn()
        #expect(!s.sleepLatched(now: t0 + 10))
        #expect(s.process(HelperRequest(command: .apply, state: discharge), now: t0 + 10).applied?.adapterEnabled == false)
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
    }

    /// The powered-on message may never come: the latch lets go after its timeout (the daemon's clock
    /// counts through sleep, so after a longer sleep it has gone by the time the Mac wakes).
    @Test func theLatchLetsGoAfterItsTimeout() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        s.systemWillSleep(now: t0)
        #expect(s.sleepLatched(now: t0 + HelperService.sleepLatchTimeout - 1))
        #expect(s.process(HelperRequest(command: .apply, state: discharge), now: t0 + 60).applied?.adapterEnabled == true)
        #expect(s.process(HelperRequest(command: .apply, state: discharge), now: t0 + HelperService.sleepLatchTimeout + 1)
            .applied?.adapterEnabled == false)
        #expect(!s.sleepLatched(now: t0 + HelperService.sleepLatchTimeout + 2))
    }

    /// The latch refuses only switching the charger off; going back to defaults is always allowed.
    @Test func resetAndSwitchOnStillWorkWhileLatched() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        s.systemWillSleep(now: t0)
        let r = s.process(HelperRequest(command: .apply, state: .safeDefault), now: t0 + 1)
        #expect(r.ok && (r.refused ?? []).isEmpty)
        #expect(s.process(HelperRequest(command: .reset), now: t0 + 2).ok)
    }
}

@Suite("Helper sleep latch, end to end with the app")
@MainActor
struct SleepLatchWiringTests {
    /// The app pauses its discharge for sleep and resumes it after wake; between the two, its re-send
    /// can't switch the charger off, even if one is handled after the notification.
    @Test func sleepLatchesAndWakeResumes() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        #expect(model.startDischarge(to: 60) == nil)
        mac.run(10, model: model)
        #expect(mac.chargerOff)
        mac.service.systemWillSleep(now: mac.now)
        #expect(!mac.chargerOff)
        // A discharge state still on its way from before the notification.
        let late = mac.service.process(HelperRequest(command: .apply, state: AppliedState(adapterEnabled: false)), now: mac.now)
        #expect(late.applied?.adapterEnabled == true && !mac.chargerOff)
        model.systemWillSleep()
        #expect(!mac.chargerOff && model.controller.manualDischargeTarget == 60)
        mac.now += 1800
        mac.service.systemHasPoweredOn()
        model.systemDidWake()
        mac.run(10, model: model)
        #expect(mac.chargerOff, "resumed after wake")
        #expect(model.controller.manualDischargeTarget == 60)
    }

    /// A short sleep where the app wakes first: its re-send arrives before the daemon's powered-on
    /// message and is refused. The discharge isn't cancelled, and a later re-send (within about 30 s)
    /// switches the charger off again.
    @Test func anAppThatWakesFirstResumesOnALaterResend() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        #expect(model.startDischarge(to: 60) == nil)
        mac.run(10, model: model)
        #expect(mac.chargerOff)
        mac.service.systemWillSleep(now: mac.now)
        model.systemWillSleep()
        mac.now += 20
        model.systemDidWake()
        mac.run(5, model: model)
        #expect(!mac.chargerOff, "still latched: the app's first re-send is refused")
        #expect(model.controller.manualDischargeTarget == 60, "not cancelled")
        mac.service.systemHasPoweredOn()
        var resumedAfter: TimeInterval?
        var waited: TimeInterval = 0
        mac.run(35, model: model) {
            waited += 5
            if resumedAfter == nil && mac.chargerOff { resumedAfter = waited }
        }
        #expect(resumedAfter != nil && resumedAfter! <= 35, "resumed by a later re-send")
        #expect(model.controller.manualDischargeTarget == 60)
    }
}
