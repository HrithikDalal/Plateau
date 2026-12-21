import Foundation
import Testing

/// Round 3 review fixes on the app side.
@Suite("Review round 3: app")
@MainActor
struct ReviewRound3AppTests {
    func launch(_ mac: FakeMac, others: OtherBatteryApps = .none, prefs: FakeMacOSLimit? = nil) -> AppModel {
        var hooks = mac.hooks
        hooks.scanOtherApps = { others }
        if let prefs { hooks.readSystemLimit = { prefs.limitReading } }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return model
    }

    /// Architect r3 minor 3: a discharge isn't queued behind the other app, to start by itself when it quits.
    @Test func aDischargeIsRefusedWhileOtherAppRunsAndSaysWhy() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = launch(mac, others: OtherBatteryApps(otherAppRunning: true))
        mac.run(10, model: model)
        #expect(model.startDischarge(to: 50)?.contains("Quit the other app") == true)
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(model.dischargeBlocker?.short == "the other app is running")
    }

    /// UX r3 R3-2: no "Plateau keeps asking" under "Plateau changes nothing while it runs".
    @Test func noKeepsAskingNoticeWhileOtherAppRuns() {
        let mac = FakeMac()
        mac.level.percent = 90
        var others = OtherBatteryApps.none
        var hooks = mac.hooks
        hooks.scanOtherApps = { others }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        others = OtherBatteryApps(otherAppRunning: true)
        mac.run(40, model: model)
        #expect(!model.notices.contains { $0.contains("keeps asking") })
    }

    /// UX r3 R3-5: a saved Automatic discharge with no helper isn't a running discharge.
    @Test func noStopDischargeWhereNoDischargeCanRun() {
        let mac = FakeMac()
        mac.installed = false
        mac.level.percent = 95
        let model = launch(mac)
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(!model.automaticDischargeRunning)
        #expect(!model.quickItems.contains { $0.action == .stopDischarge })
    }

    /// UX r3 R3-4: the question names the limit that will be set.
    @Test func aLinkBelowMacOSsRangeNamesTheLimitThatWillBeSet() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let model = launch(mac, prefs: prefs)
        mac.run(10, model: model)
        #expect(model.canSetMacOSLimit)
        var asked: String?
        model.confirmLink = { asked = $0; return true }
        model.handle(url: try #require(URL(string: "plateau://limit/70")))
        #expect(asked?.hasPrefix("Set the charge limit to 80% (asked for 70%") == true, "\(asked ?? "nil")")
        #expect(AppModel.linkDescription(["limit", "70"]) == "Set the charge limit to 70%", "Plateau's own limit takes 70")
    }
}

/// UX r3 R3-3: pressing a button twice for the same refusal still answers.
@Suite("A repeated answer renews")
@MainActor
struct RepeatedAnswerTests {
    @Test func theSameRefusalTwiceRenewsItsTimeAndCounts() {
        let mac = FakeMac()
        mac.cablePluggedIn = false
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.toggleTopUp()
        let first = model.lastActionMessageAt
        #expect(model.lastActionMessage?.hasPrefix("Top up didn't start") == true)
        mac.run(60, model: model)
        model.toggleTopUp()
        #expect(model.actionMessageRepeats == 1)
        #expect((model.lastActionMessageAt ?? .distantPast) > (first ?? .distantFuture), "the five minutes start again")
    }

    @Test func aMessageFromReadingsIsntCountedAsARepeat() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.lastActionMessage = "x"
        model.lastActionMessage = "x"
        #expect(model.actionMessageRepeats == 0)
    }
}

/// UX r2 R2-1: a scheduled Low Power task is logged when the helper answers, not before.
@Suite("Schedule: Low Power waits for the helper")
@MainActor
struct ScheduleLowPowerOutcomeTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        return model
    }

    @Test func itSaysSentThenDone() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, lowPowerMode: true))
        let model = start(mac)
        mac.replyDelay = 2
        var final: String?
        #expect(model.perform(.lowPowerMode(true)) { final = $0 } == AppModel.sentToHelperOutcome)
        #expect(final == nil, "not settled before the helper answers")
        mac.run(5, model: model)
        #expect(final == "Done")
        #expect(mac.pmsetCalls.count == 1)
    }

    @Test func aHelperThatDoesntAnswerIsLoggedAsFailed() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, lowPowerMode: true))
        let model = start(mac)
        mac.replyDelay = 30                                  // past the client's timeout
        var final: String?
        _ = model.perform(.lowPowerMode(true)) { final = $0 }
        mac.run(15, model: model)
        #expect(final == "Failed: Low Power Mode wasn't changed: the helper didn't answer")
    }
}

/// Round 4 UI review fixes.
@Suite("Review round 4: app")
@MainActor
struct ReviewRound4AppTests {
    /// M1: no Top up or Discharge alongside a calibration.
    @Test func noTopUpOrDischargeDuringACalibration() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.simulation = true
        model.sim.charge = 70
        model.tick(advanceSimulation: false)
        model.startCalibration()
        #expect(model.controller.calibration != nil)
        #expect(model.topUpBlocker?.short == "Calibrating")
        #expect(model.dischargeBlocker?.short == "Calibrating")
        #expect(model.startDischarge(to: 50) != nil)
        model.toggleTopUp()
        #expect(!model.controller.topUpActive)
    }

    /// M2: a saved Automatic discharge doesn't steer where it can't run.
    @Test func aSavedAutomaticDischargeIsIgnoredWithoutTheHelper() {
        let mac = FakeMac()
        mac.installed = false
        mac.level.percent = 95
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(model.requested.adapterEnabled, "nothing asks for the charger off")
        #expect(!model.notices.contains { $0.contains("Discharge needs the helper") })
    }

    /// M4: an old reading isn't shown as live.
    @Test func aReadingIsDroppedAfterTheGrace() {
        let mac = FakeMac()
        var readable = true
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable ? read($0) : nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        readable = false
        mac.run(5, model: model)
        #expect(model.snapshot != nil, "one failed read: the reading stays")
        mac.run(15, model: model)
        #expect(model.snapshot == nil, "past the grace it's gone")
        readable = true
        mac.run(5, model: model)
        #expect(model.snapshot != nil)
    }
}

@Suite("Round 4 UI minors")
@MainActor
struct ReviewRound4MinorTests {
    /// m4: a reply a moment late doesn't flash "hasn't confirmed"; one that stays missing still does.
    @Test func theNoticeWaitsForAnOverdueReply() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        mac.run(10, model: model)
        mac.smc.failWrite = { key, bytes in key == "CHIE" && bytes == [0x08] }
        _ = model.startDischarge(to: 50)
        #expect(!model.notices.contains { $0.contains("hasn't confirmed") }, "not at once")
        mac.run(5, model: model)
        #expect(model.notices.contains { $0.contains("hasn't confirmed") }, "but once it's overdue")
    }

    /// m11: Plateau's own limit range is named too, and a blocked limit isn't asked about first.
    @Test func aLinkBelowPlateausRangeNamesTheLimitSet() throws {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.simulation = true
        var asked: String?
        model.confirmLink = { asked = $0; return true }
        model.handle(url: try #require(URL(string: "plateau://limit/5")))
        let low = model.limitInputRange.lowerBound
        #expect(asked?.hasPrefix("Set the charge limit to \(low)% (asked for 5%") == true, "\(asked ?? "nil")")
    }

    @Test func aBlockedLimitLinkIsntAskedAbout() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        var asked = false
        model.confirmLink = { _ in asked = true; return true }
        model.handle(url: try #require(URL(string: "plateau://limit/90")))
        #expect(!asked)
        #expect(model.lastActionMessage?.contains("System Settings → Battery") == true)
    }
}

/// Round 4 code review fixes.
@Suite("Review round 4: code")
@MainActor
struct ReviewRound4CodeTests {
    func start(_ mac: FakeMac, _ hooks: AppHooks? = nil) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks ?? mac.hooks)
        model.start()
        mac.run(10, model: model)
        return model
    }

    /// MAJOR: while Plateau runs, the helper is never asked to hold; only the quit request asks.
    @Test func theHoldIsAskedForOnlyWhenQuitting() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, chargeInhibit: true))
        var states: [AppliedState] = []
        var hooks = mac.hooks
        let send = hooks.sendToHelper
        hooks.sendToHelper = { r, done in if let st = r.state { states.append(st) }; send(r, done) }
        let model = start(mac, hooks)
        model.settings.keepLimitWhenAppClosed = true
        mac.level.percent = 70
        _ = model.startDischarge(to: 50)
        mac.run(30, model: model)
        #expect(!states.isEmpty && !states.contains { $0.holdOnDisconnect }, "running: never a hold")
        model.shutdown()
        // (This Mac's fake helper drops the hold: it has no key to pause charging. What counts is the ask.)
        #expect(states.last?.holdOnDisconnect == true, "quitting: the hold is asked for")
        #expect(states.last?.adapterEnabled == true, "and the charger always comes back")
    }

    /// MAJOR (b): quitting without a current reading keeps nothing paused.
    @Test func quittingWithoutAReadingReleasesCharging() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, chargeInhibit: true))
        mac.level.percent = 85                      // above the 80% limit: Plateau wants charging paused
        var readable = true
        var states: [AppliedState] = []
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable ? read($0) : nil }
        let send = hooks.sendToHelper
        hooks.sendToHelper = { r, done in if let st = r.state { states.append(st) }; send(r, done) }
        let model = start(mac, hooks)
        model.settings.keepLimitWhenAppClosed = true
        mac.run(10, model: model)
        #expect(!model.requested.allowCharging, "a pause is wanted")
        readable = false
        mac.run(20, model: model)
        #expect(model.snapshot == nil)
        model.shutdown()
        #expect(states.last?.allowCharging == true, "nothing kept paused without a reading")
        #expect(states.last?.holdOnDisconnect != true)
    }

    /// MINOR 1: in a link error an automatic discharge doesn't keep the charger off. On main (protocol 2,
    /// status polls only) the helper's watchdog ends it; helper-next's retry ends it within seconds.
    @Test func aLinkErrorEndsAnAutomaticDischargeWithinTheWatchdog() {
        let mac = FakeMac()
        mac.level.percent = 95
        let model = start(mac)
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(mac.chargerOff, "automatic discharge running")
        mac.replyDelay = 30                        // replies lost; the helper still acts
        mac.run(120, model: model)
        #expect(!model.requested.adapterEnabled == false, "the app no longer asks for it off")
        #expect(!mac.chargerOff, "the charger is back within the watchdog's bound")
    }

    /// MINOR 2: after a Stop the app doesn't call it "On battery" until the next reading.
    @Test func aStopDoesntReadAsOnBatteryBeforeTheNextReading() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = start(mac)
        _ = model.startDischarge(to: 50)
        mac.run(5, model: model)
        #expect(model.chargerHeldOff && model.snapshot?.isPluggedIn == false, "this Mac reports the charger off as unplugged")
        model.stopDischarge()
        #expect(!model.chargerHeldOff)
        #expect(model.effectivelyPluggedIn, "still plugged in until the next reading")
        #expect(model.topUpBlocker?.short != "Plug in first")
        mac.run(5, model: model)
        #expect(model.effectivelyPluggedIn)
    }
}

@Suite("the other app starting during a discharge")
@MainActor
struct OtherAppStartsDuringDischargeTests {
    @Test func theDischargeEndsInsteadOfWaiting() {
        let mac = FakeMac()
        mac.level.percent = 70
        var others = OtherBatteryApps.none
        var hooks = mac.hooks
        hooks.scanOtherApps = { others }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        #expect(model.startDischarge(to: 50) == nil)
        others = OtherBatteryApps(otherAppRunning: true)
        mac.run(40, model: model)
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(model.lastActionMessage?.contains("the other app started") == true)
        others = .none
        mac.run(40, model: model)
        #expect(!mac.chargerOff, "nothing restarts when the other app quits")
    }
}

/// UI r5 M1/M2: once a reading is dropped, nothing reads "no reading" as "unplugged, nothing running".
@Suite("Reading lost")
@MainActor
struct ReadingLostTests {
    func dropAfterADischarge() -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, lowPowerMode: true))
        mac.level.percent = 70
        var readable = true
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable ? read($0) : nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 50)
        mac.run(5, model: model)
        #expect(model.chargerHeldOff)
        readable = false
        mac.run(20, model: model)
        return (mac, model)
    }

    @Test func nothingIsShownAsRunning() {
        let (_, model) = dropAfterADischarge()
        #expect(model.readingLost && model.snapshot == nil)
        #expect(model.requested.mode != .discharging, "not the last mode")
        #expect(!model.chargerHeldOff)
        #expect(model.displayMode != .discharging, "the menu bar's mode isn't the last one either")
        #expect(!model.quickItems.contains { $0.action == .stopDischarge }, "the menu doesn't offer to stop what isn't running")
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(model.lastActionMessage?.contains("discharge") == true, "and it says the discharge stopped")
    }

    /// Code r6 MAJOR 2: the hardware is handed back when the reading goes, not at the watchdog.
    @Test func theChargerIsHandedBackAsTheReadingGoes() {
        let (mac, model) = dropAfterADischarge()
        #expect(model.readingLost)
        #expect(!mac.chargerOff, "back on at once, so \"stopped\" is true")
    }

    /// Code r6 MAJOR 2: a limit lifted for a Top up is put back while the battery can't be read.
    @Test func aLiftedLimitIsPutBackWhileUnreadable() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        mac.level.percent = 60
        var readable = true
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable ? read($0) : nil }
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        model.toggleTopUp()
        #expect(prefs.values.limit == 100)
        readable = false
        mac.run(120, model: model)
        #expect(model.readingLost && !model.controller.topUpActive)
        #expect(prefs.values.limit == 80 && model.controller.macOSLimitLiftedFrom == nil, "put back without a reading")
    }

    /// Code r5 MAJOR 3: when the reading comes back, the old discharge doesn't switch the charger off again.
    @Test func theOldDischargeDoesntComeBackWithTheReading() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, lowPowerMode: true))
        mac.level.percent = 70
        var readable = true
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable ? read($0) : nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 50)
        mac.run(5, model: model)
        readable = false
        mac.run(200, model: model)
        #expect(!mac.chargerOff, "the watchdog put the charger back")
        readable = true
        mac.run(20, model: model)
        #expect(!mac.chargerOff, "nothing switches it off again unasked")
        #expect(model.controller.manualDischargeTarget == nil)
    }

    /// Code r5 MAJOR 3: still true ten minutes later, after the helper's watchdog has acted.
    @Test func itStaysThatWayAfterTheWatchdog() {
        let (mac, model) = dropAfterADischarge()
        mac.run(600, model: model)
        #expect(model.readingLost && !model.chargerHeldOff)
        #expect(model.displayMode != .discharging)
        #expect(!mac.chargerOff, "the watchdog put the charger back")
    }

    @Test func everyActionSaysTheBatteryIsUnreadable() {
        let (mac, model) = dropAfterADischarge()
        #expect(model.dischargeBlocker?.short == "Battery unreadable")
        #expect(model.topUpBlocker?.short == "Battery unreadable")
        #expect(model.calibrationBlocker == AppModel.readingLostReason.full)
        model.setLowPowerMode(true)
        #expect(mac.pmsetCalls.isEmpty, "no source is guessed")
        #expect(model.lastActionMessage?.contains("can't read the battery") == true)
        model.dismissActionMessage()
        model.run(.topUp)
        #expect(model.lastActionMessage != nil, "the right-click menu's choice says why it did nothing")
    }
}

@Suite("Round 5 UI minors")
@MainActor
struct Round5UIMinorTests {
    @Test func aLongUnknownLinkIsShortenedInTheMessage() {
        let mac = FakeMac()
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        let long = "plateau://" + String(repeating: "x", count: 3000)
        model.handle(url: URL(string: long)!)
        let message = model.lastActionMessage ?? ""
        #expect(message.hasPrefix("Unknown link: plateau://xxx"))
        #expect(message.count <= "Unknown link: ".count + 60)
        #expect(message.hasSuffix("\u{2026}"))
        model.handle(url: URL(string: "plateau://awake/" + String(repeating: "9", count: 500))!)
        #expect((model.lastActionMessage ?? "").count <= "Keep-awake links take 30, 60, 180, on or off: ".count + 60)
        #expect(AppModel.shortLink(URL(string: "plateau://topup")!) == "plateau://topup")
        withExtendedLifetime(mac) {}
    }
}

@Suite("Review round 5: code")
@MainActor
struct ReviewRound5CodeTests {
    /// MAJOR 1: quitting while simulating keeps nothing paused, even with "Keep the limit after quitting".
    @Test func quittingWhileSimulatingKeepsNoPause() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, chargeInhibit: true))
        mac.level.percent = 40                      // the real battery wants charging
        var states: [AppliedState] = []
        var hooks = mac.hooks
        let send = hooks.sendToHelper
        hooks.sendToHelper = { r, done in if let st = r.state { states.append(st) }; send(r, done) }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.settings.keepLimitWhenAppClosed = true
        mac.run(10, model: model)
        model.sim = SimulatedBattery(charge: 90, pluggedIn: true)
        model.simulation = true
        mac.run(10, model: model)
        #expect(!model.requested.allowCharging, "the simulator wants a pause")
        states.removeAll()
        model.shutdown()
        #expect(states.last?.allowCharging == true, "nothing from the simulator is kept")
        #expect(states.last?.holdOnDisconnect != true)
    }

    /// MAJOR 1: leaving the simulator, its reading doesn't stand in for the real battery's.
    @Test func leavingTheSimulatorDropsItsReading() {
        let mac = FakeMac()
        var readable = true
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable ? read($0) : nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.sim = SimulatedBattery(charge: 90, pluggedIn: true)
        model.simulation = true
        mac.run(5, model: model)
        #expect(model.snapshot != nil, "the simulator's reading")
        readable = false
        model.simulation = false
        #expect(model.snapshot == nil, "the pretend reading is gone")
        #expect(model.readingLost && model.requested.allowCharging)
        readable = true
        mac.run(5, model: model)
        #expect(model.snapshot != nil && !model.readingLost)
    }
}

@Suite("Review round 5: code, MAJOR 2")
@MainActor
struct ChargerReturnAskedTests {
    /// Replies lost during an automatic discharge: the app asks for the charger back at once and, until
    /// the helper confirms, says so instead of "switched off".
    @Test func aReturnNotYetConfirmedIsShownAsAsked() {
        let mac = FakeMac()
        mac.level.percent = 95
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(mac.chargerOff && model.chargerHeldOff && !model.chargerReturnAsked)
        mac.replyDelay = 30                        // replies lost; the helper still acts
        mac.run(40, model: model)
        #expect(model.requested.adapterEnabled, "the app wants the charger back")
        #expect(model.chargerHeldOff, "the release isn't confirmed during the link error")
        if model.lastSentAsksChargerOn {
            // helper-next: its retry sends the apply, so the charger is back on. Shown as asked until a
            // later reading confirms it (code r7 UI M1); never drawn off while it's on.
            #expect(!mac.chargerOff)
            #expect(model.chargerReturnAsked || !model.chargerShownOff)
            #expect(!model.chargerShownOff, "the battery rests at the limit, and that reading confirms it")
        } else {
            // main: its retry is a status poll, so nothing asked for the charger: it is still off, and
            // shown off until the helper's watchdog (code r6 MAJOR 3).
            #expect(!model.chargerReturnAsked && model.chargerShownOff)
            #expect(mac.chargerOff, "and it really is off")
        }
        mac.replyDelay = 0
        mac.run(150, model: model)
        #expect(!model.chargerReturnAsked, "nothing left unconfirmed once replies arrive")
    }
}

@Suite("Review round 5: code minors")
@MainActor
struct ReviewRound5CodeMinorTests {
    /// Minor 4: at a 20 s interval one failed read doesn't blank the readout.
    @Test func oneFailedReadAtASlowIntervalKeepsTheReading() {
        let mac = FakeMac()
        var readable = true
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable ? read($0) : nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.updateInterval = 20
        mac.run(40, every: 20, model: model)
        readable = false
        mac.run(20, every: 20, model: model)
        #expect(model.snapshot != nil, "one missed read at 20 s")
        mac.run(20, every: 20, model: model)
        #expect(model.snapshot == nil, "two missed reads: dropped")
    }

    /// Minor 5: a Stop's bridge doesn't carry into the simulator.
    @Test func theStopBridgeDoesntCarryIntoTheSimulator() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        _ = model.startDischarge(to: 50)
        mac.run(5, model: model)
        model.stopDischarge()
        model.sim = SimulatedBattery(charge: 60, pluggedIn: false)
        model.simulation = true
        #expect(!model.effectivelyPluggedIn, "the pretend battery is unplugged")
    }
}

@Suite("Review round 6: UI")
@MainActor
struct ReviewRound6UITests {
    /// M1: the simulator isn't marked unreadable because the real battery was.
    @Test func theSimulatorIsntMarkedUnreadable() {
        let mac = FakeMac()
        var hooks = mac.hooks
        hooks.readBattery = { _ in nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(30, model: model)
        #expect(model.readingLost && model.batteryReadFailing)
        model.simulation = true
        mac.run(600, model: model)
        #expect(!model.readingLost && !model.batteryReadFailing)
        #expect(model.topUpBlocker?.short != "Battery unreadable")
        #expect(!model.warnings.contains(AppModel.batteryUnreadableNotice))
    }

    /// M2: a reading that shows the battery charging confirms a charger asked back on.
    @Test func aChargingReadingConfirmsTheChargerAskedBack() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        _ = model.startDischarge(to: 50)
        mac.run(10, model: model)
        #expect(model.chargerShownOff)
        mac.replyDelay = 30                        // replies lost; the helper still acts
        model.stopDischarge()
        mac.charging = true                        // once the charger is back, the battery charges
        mac.amperageMA = 2000
        mac.run(20, model: model)
        #expect(!mac.chargerOff, "the helper switched it back on")
        #expect(model.chargerHeldOff, "the reply that would confirm it is lost")
        let s = model.snapshot
        #expect(s?.isPluggedIn == true && (s?.isCharging == true || (s?.amperageMA ?? 0) > 50), "the reading shows it charging")
        #expect(!model.chargerShownOff && !model.chargerReturnAsked, "the reading confirms it")
        #expect(model.powerFlowChargerOn)
        mac.charging = false; mac.amperageMA = -800  // no charge flowing: nothing confirms it, so it stays "asked"
        mac.run(5, model: model)
        if model.chargerHeldOff { #expect(model.chargerReturnAsked) }
    }
}

@Suite("Review round 6: UI minors")
@MainActor
struct ReviewRound6UIMinorTests {
    /// Minor 7: an ordinary Stop doesn't flash "asked back on" before the reply.
    @Test func anOrdinaryStopDoesntFlashAskedBackOn() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        _ = model.startDischarge(to: 50)
        mac.run(10, model: model)
        mac.replyDelay = 1                         // the reply is a second late
        model.stopDischarge()
        #expect(!model.chargerReturnAsked, "not within the first two seconds")
        withExtendedLifetime(mac) {}
    }

    /// Minor 11: the app's name keeps its capital.
    @Test func namesKeepTheirCapital() {
        #expect("Plateau can't read the battery".lowercasedFirst == "Plateau can't read the battery")
        #expect("Plug in first".lowercasedFirst == "plug in first")
    }
}

@Suite("Review round 7: UI")
@MainActor
struct ReviewRound7UITests {
    /// M1: a charger asked back on is confirmed by a later reading with the battery resting, not only charging.
    @Test func aRestingBatteryConfirmsTheChargerAskedBack() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        _ = model.startDischarge(to: 50)
        mac.amperageMA = -900                      // draining while the charger is off
        mac.run(10, model: model)
        #expect(model.chargerShownOff)
        mac.amperageMA = 0                         // as the charger comes back, the battery rests
        mac.replyDelay = 30                        // replies lost; the helper still acts
        model.stopDischarge()
        // A reading from before the ask that happens to say "plugged, resting" (a Mac that reports the
        // cable while the charger is off) confirms nothing.
        var old = model.snapshot!
        old.isPluggedIn = true
        old.amperageMA = 0
        old.timestamp = (model.chargerOnAskedAt ?? Date()) - 1
        model.snapshot = old
        #expect(model.chargerShownOff, "the reading is from before the ask")
        mac.run(10, model: model)
        #expect(!mac.chargerOff && model.chargerHeldOff, "back on, unconfirmed by the helper")
        #expect(!model.chargerShownOff && model.powerFlowChargerOn, "a later reading, plugged and resting, confirms it")
    }
}

@Suite("Review round 7: the helper may still hold the charger off")
@MainActor
struct ChargerMayStillBeOffTests {
    /// Replies lost during an automatic discharge: whatever the build's retry, the charger is never shown
    /// as unplugged ("On battery") while the helper still holds it off.
    @Test func neverShownUnpluggedWhileTheHelperHoldsItOff() {
        let mac = FakeMac()
        mac.level.percent = 95
        mac.amperageMA = -900
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(mac.chargerOff && model.chargerShownOff)
        mac.replyDelay = 30                        // replies lost; the helper still acts
        var wrong: [Int] = []
        for t in stride(from: 5, through: 160, by: 5) {
            mac.run(5, model: model)
            if mac.chargerOff && !model.chargerShownOff { wrong.append(t) }
            if mac.chargerOff, let p = model.physical, !p.pluggedIn { wrong.append(-t) }
        }
        #expect(wrong.isEmpty, "seconds shown on or unplugged while the charger was off: \(wrong)")
    }
}

@Suite("Review round 7: code")
@MainActor
struct ReviewRound7CodeTests {
    func unreadableAfterDischarge(_ mac: FakeMac, readable: @escaping () -> Bool) -> AppModel {
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable() ? read($0) : nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 50)
        mac.run(5, model: model)
        return model
    }

    /// MAJOR 2: with the link already in error when the reading goes, the reset still goes out, and
    /// is sent again until a reply confirms it.
    @Test func theHandBackIsSentInALinkErrorAndUntilConfirmed() {
        let mac = FakeMac()
        mac.level.percent = 70
        var readable = true
        let model = unreadableAfterDischarge(mac) { readable }
        #expect(mac.chargerOff)
        mac.helperDown = true                      // the link goes into error
        mac.run(10, model: model)
        readable = false
        mac.run(20, model: model)                  // the reading is dropped while the helper is unreachable
        #expect(model.readingLost && mac.chargerOff, "nothing could reach the helper yet")
        mac.helperDown = false
        mac.run(10, model: model)
        #expect(!mac.chargerOff, "the owed reset went out once the helper answered, before the watchdog")
        #expect(model.lastActionMessage?.contains("stopped") == true)
    }

    /// Probe B1, measured by what is drawn: the hand-back reset fails (helper down) and the reading
    /// returns while the helper still holds the charger off. The charger is drawn off throughout,
    /// never as on or unplugged (the reviewer's probe counted `chargerHeldOff`, not the shown state).
    @Test func aFailedHandBackLeavesTheChargerShownOff() {
        let mac = FakeMac()
        mac.level.percent = 70
        var readable = true
        let model = unreadableAfterDischarge(mac) { readable }
        #expect(mac.chargerOff)
        mac.helperDown = true
        readable = false
        mac.run(20, model: model)                  // reading dropped; the reset fails
        #expect(model.readingLost && mac.chargerOff)
        readable = true
        var shownOnWhileOff = 0
        mac.run(40, model: model) {
            if mac.chargerOff && model.snapshot != nil && !model.chargerShownOff { shownOnWhileOff += 1 }
        }
        #expect(mac.chargerOff, "the helper is still down; nothing switched it back yet")
        #expect(shownOnWhileOff == 0, "drawn as on for \(shownOnWhileOff) ticks while the helper held it off")
    }

    /// MAJOR 1: a lift sent mid-charge and not yet shown, then the reading lost: still Plateau's to put back.
    @Test func aLiftNotYetShownIsPutBackWithoutAReading() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        prefs.defersWhile = { true }              // macOS takes the lift only at the next percent
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        mac.level.percent = 60
        mac.charging = true
        var readable = true
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { readable ? read($0) : nil }
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        model.toggleTopUp()
        readable = false
        mac.run(300, model: model)
        #expect(model.readingLost && !model.controller.topUpActive)
        #expect(prefs.values.limit == 80, "put back, not left at 100%")
    }
}
