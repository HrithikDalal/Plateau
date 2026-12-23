import Foundation
import Testing

/// The actions the popover's buttons and the menu-bar icon's right-click menu both offer.
@Suite("Quick actions: popover buttons and the right-click menu")
@MainActor
struct QuickActionsTests {
    func start(policy: WritePolicy, percent: Int = 85) -> (FakeMac, AppModel) {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: policy, macOSLimit: prefs)
        mac.level.percent = percent
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return (mac, model)
    }

    @Test func withEverySwitchOffEachSaysWhyAndRunningItDoesNothing() {
        let (mac, model) = start(policy: WritePolicy())
        let items = model.quickItems
        #expect(items.map(\.action) == [.discharge, .topUp, .calibrate, .pause])
        #expect(items.allSatisfy { $0.disabledReason != nil })
        #expect(items[0].disabledReason == "Waiting for the charger switch check on this Mac")
        model.run(.discharge)
        model.run(.topUp)
        #expect(model.controller.manualDischargeTarget == nil && !model.controller.topUpActive)
        #expect(!mac.chargerOff)
    }

    /// Without the helper, the first step named is installing it, not checking the switch.
    @Test func withoutTheHelperTheReasonIsTheHelper() {
        let mac = FakeMac()
        mac.installed = false
        mac.helperDown = true
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        #expect(model.feature(.discharge)?.state == .needsHelper)
        #expect(model.dischargeBlocker?.short == "Needs helper")
        #expect(model.calibrationBlockers == ["Needs Plateau's helper, which isn't installed or isn't answering"])
    }

    /// A plateau:// link, once confirmed, still can't start what the button wouldn't.
    @Test func linksPassTheSameChecksAsTheButtons() throws {
        let (mac, model) = start(policy: WritePolicy())
        model.confirmLink = { _ in true }
        model.handle(url: try #require(URL(string: "plateau://discharge/60")))
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(model.lastActionMessage == "Discharge didn't start: waiting for the charger switch check on this Mac.")
        model.handle(url: try #require(URL(string: "plateau://topup")))
        #expect(!model.controller.topUpActive)
        #expect(model.lastActionMessage?.hasPrefix("Top up didn't start: ") == true)
        model.handle(url: try #require(URL(string: "plateau://calibrate")))
        #expect(model.controller.calibration == nil)
        #expect(model.lastActionMessage?.hasPrefix("Calibration didn't start: ") == true)
        mac.run(10, model: model)
        #expect(!mac.chargerOff)
    }

    @Test func aDischargeLinkMayNameATargetBelowTheLimit() throws {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true), percent: 79)
        model.confirmLink = { _ in true }
        #expect(model.dischargeBlocker?.short == "Below the limit", "79% is below an 80% limit, not at it")
        model.handle(url: try #require(URL(string: "plateau://discharge/60")))
        #expect(model.controller.manualDischargeTarget == 60)
        mac.cablePluggedIn = false
        model.stopDischarge()
        mac.run(10, model: model)
        model.handle(url: try #require(URL(string: "plateau://discharge/50")))
        #expect(model.controller.manualDischargeTarget == nil, "unplugged: nothing to discharge from")
    }

    @Test func dischargeStartsAndBecomesStop() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true))
        #expect(model.quickItems.first == AppModel.QuickItem(title: "Discharge to 80%", action: .discharge))
        model.run(.discharge)
        #expect(model.controller.manualDischargeTarget == 80)
        #expect(model.quickItems.first == AppModel.QuickItem(title: "Stop discharge", action: .stopDischarge))
        mac.run(10, model: model)
        #expect(mac.chargerOff)
        model.run(.stopDischarge)
        mac.run(10, model: model)
        #expect(model.controller.manualDischargeTarget == nil && !mac.chargerOff)
    }

    /// A tile blocked because its feature can't be used here explains itself (Hardware & Safety,
    /// at that feature's row) and runs nothing; a tile blocked for a reason of the moment does nothing.
    @Test func aBlockedTileExplainsWhereThePageCanAndRunsNothing() {
        let (mac, model) = start(policy: WritePolicy())
        #expect(model.tap(.discharge) == .explain(feature: "Discharge / automatic discharge"))
        #expect(model.tap(.topUp) == .explain(feature: "Top Up"))
        #expect(model.tap(.calibrate) == .explain(feature: "Calibration"))
        mac.run(5, model: model)
        #expect(model.controller.manualDischargeTarget == nil && !model.controller.topUpActive && model.controller.calibration == nil)
        #expect(!mac.chargerOff)
    }

    @Test func aReasonOfTheMomentIsNotSentToHardwareAndSafety() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true), percent: 80)
        #expect(model.dischargeBlocker?.short == "At the limit")
        #expect(model.explainingFeature(.discharge) == nil)
        #expect(model.tap(.discharge) == .nothing)
        #expect(model.controller.manualDischargeTarget == nil)
        mac.cablePluggedIn = false
        mac.run(5, model: model)
        #expect(model.dischargeBlocker?.short == "Plug in first")
        #expect(model.tap(.discharge) == .nothing)
        #expect(!model.controller.topUpActive)
    }

    @Test func anAvailableTileRuns() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true))
        #expect(model.tap(.discharge) == .ran)
        #expect(model.controller.manualDischargeTarget == 80)
        #expect(model.tap(.stopDischarge) == .ran)
        mac.run(5, model: model)
        #expect(model.controller.manualDischargeTarget == nil && !mac.chargerOff)
    }

    /// One decision, five ways in (popover, menu, link, schedule, Charge Control). Each
    /// gets the same refusal; none starts anything.
    @Test func everyWayInPassesTheSameCheck() throws {
        let (mac, model) = start(policy: WritePolicy())
        let why = "Waiting for the charger switch check on this Mac"
        #expect(model.dischargeRefusal(to: 60) == why)
        #expect(model.startDischarge(to: 60) == why, "Charge Control's button")
        #expect(model.tap(.discharge) != .ran, "the popover tile")
        model.run(.discharge)                                  // the right-click menu
        model.confirmLink = { _ in true }
        model.handle(url: try #require(URL(string: "plateau://discharge/60")))
        #expect(model.lastActionMessage == "Discharge didn't start: waiting for the charger switch check on this Mac.")
        #expect(model.perform(.dischargeTo(60)) == "Skipped: waiting for the charger switch check on this Mac.")
        #expect(model.perform(.topUp).hasPrefix("Skipped: "), "a scheduled Top up this Mac can't do is a skip, not a run")
        #expect(model.scheduleHint(for: .dischargeTo(60)) == "As things stand this would be skipped: waiting for the charger switch check on this Mac.")
        mac.run(5, model: model)
        #expect(model.controller.manualDischargeTarget == nil && !model.controller.topUpActive && !mac.chargerOff)
    }

    @Test func aTargetAtOrAboveTheChargeIsRefusedEverywhere() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true), percent: 70)
        #expect(model.startDischarge(to: 70) == "Already at or below 70%")
        #expect(model.perform(.dischargeTo(75)) == "Skipped: already at or below 75%.")
        #expect(model.startDischarge(to: 50) == nil)
        #expect(model.controller.manualDischargeTarget == 50)
        withExtendedLifetime(mac) {}
    }

    @Test func atTheLimitDischargeIsOfferedButNotRunnable() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true), percent: 80)
        #expect(model.quickItems.first?.disabledReason == "Already at the 80% limit")
        #expect(model.dischargeBlocker?.short == "At the limit")
        model.run(.discharge)
        #expect(model.controller.manualDischargeTarget == nil)
        withExtendedLifetime(mac) {}
    }

    @Test func withAutomaticDischargeOnThereIsNoDischargeItem() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true))
        model.settings.automaticDischarge = true
        #expect(!model.quickItems.contains { $0.action == .discharge })
        withExtendedLifetime(mac) {}
    }

    @Test func topUpWhereMacOSsLimitCanBeLiftedStartsAndStops() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true))
        #expect(model.quickItems.contains(AppModel.QuickItem(title: "Top up to 100%", action: .topUp)))
        model.run(.topUp)
        #expect(model.controller.topUpActive)
        #expect(model.quickItems.contains(AppModel.QuickItem(title: "Stop top up", action: .stopTopUp)))
        model.run(.stopTopUp)
        #expect(!model.controller.topUpActive)
        withExtendedLifetime(mac) {}
    }

    /// Top up works through macOS's limit, so it waits for that check, and says so.
    @Test func topUpSaysWhichCheckItWaitsFor() {
        let (_, model) = start(policy: WritePolicy(adapterControl: true))
        #expect(model.feature(.topUp)?.state == .writeDisabled)
        #expect(model.topUpBlocker?.full.hasPrefix("Waiting for the macOS Charge Limit check") == true)
    }

    @Test func anAutomaticDischargeCanBeStoppedFromThePopover() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true), percent: 95)
        model.settings.automaticDischarge = true
        mac.run(20, model: model)
        #expect(model.automaticDischargeRunning && mac.chargerOff)
        #expect(model.quickItems.first == AppModel.QuickItem(title: "Stop discharge", action: .stopDischarge))
        model.run(.stopDischarge)
        mac.run(10, model: model)
        #expect(!model.settings.automaticDischarge && !mac.chargerOff)
        #expect(model.lastActionMessage == "Automatic discharge is off now. Switch it on again in Charge Control.")
    }

    /// No Top up or Discharge alongside a calibration.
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

    /// A saved Automatic discharge doesn't steer where it can't run.
    @Test func aSavedAutomaticDischargeIsIgnoredWithoutTheHelper() {
        let mac = FakeMac()
        mac.installed = false
        mac.level.percent = 95
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.settings.automaticDischarge = true
        mac.run(10, model: model)
        #expect(model.requested.adapterEnabled, "nothing asks for the charger off")
        #expect(!model.automaticDischargeRunning)
        #expect(!model.quickItems.contains { $0.action == .stopDischarge })
        #expect(!model.notices.contains { $0.contains("Discharge needs the helper") })
    }
}

/// Overlapping macOS-limit sends (arrow keys on the slider), with replies arriving late.
@Suite("macOS's limit: overlapping sends")
@MainActor
struct OverlappingLimitSendTests {
    @Test func aLateFailureOfAnOlderSendDoesntUndoTheNewerOne() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(macOSChargeLimit: true), macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let forward = hooks.sendToHelper
        var held: [(Int, @MainActor (Result<HelperResponse, Error>) -> Void)] = []
        hooks.sendToHelper = { req, done in
            if req.command == .setMacOSLimit { held.append((req.macOSLimit ?? 0, done)) } else { forward(req, done) }
        }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        #expect(model.canSetMacOSLimit)
        model.setLimit(85)
        model.setLimit(90)
        #expect(held.map(\.0) == [85, 90])
        held[0].1(.failure(HelperClient.ClientError.connectFailed(ECONNREFUSED)))
        #expect(model.settings.chargeLimit == 90, "the older failure doesn't undo 90")
        #expect(model.pendingMacOSLimit?.value == 90)
        #expect(model.lastActionMessage == nil)
        held[1].1(.failure(HelperClient.ClientError.connectFailed(ECONNREFUSED)))
        #expect(model.settings.chargeLimit == 80, "the latest failed: back to before the run of sends")
        #expect(model.pendingMacOSLimit?.value == nil)
        #expect(model.lastActionMessage?.hasPrefix("macOS's Charge Limit wasn't changed") == true)
    }
}

@Suite("Action messages")
@MainActor
struct ActionMessageTests {
    @Test func aMessageClearsAfterFiveMinutesOrWhenDismissed() {
        let mac = FakeMac(policy: WritePolicy())
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        model.startCalibration()
        #expect(model.lastActionMessage?.hasPrefix("Calibration didn't start") == true)
        mac.run(295, model: model)
        #expect(model.lastActionMessage != nil)
        mac.run(5, model: model)
        #expect(model.lastActionMessage == nil, "gone after five minutes")
        model.startCalibration()
        model.dismissActionMessage()
        #expect(model.lastActionMessage == nil && model.lastActionMessageAt == nil)
    }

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

@Suite("The pause and limit links where Plateau can't set the limit")
@MainActor
struct PauseChargingTests {
    /// Where macOS's limit holds the battery and Plateau can't set it, nothing saved changes.
    @Test func whereMacOSHoldsTheLimitNothingSavedChanges() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        mac.level.percent = 70
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.confirmLink = { _ in true }
        let before = model.settings.chargeLimit
        #expect(model.limitHeldByMacOS && !model.canSetMacOSLimit)
        model.handle(url: try #require(URL(string: "plateau://pause")))
        #expect(model.settings.chargeLimit == before)
        #expect(model.lastActionMessage?.hasPrefix("Charging wasn't paused: ") == true)
    }

    /// A limit link asked, then nothing changed, with no word.
    @Test func aLimitLinkWhereMacOSHoldsTheLimitSaysWhy() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        var hooks = mac.hooks
        hooks.readSystemLimit = { prefs.limitReading }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        model.confirmLink = { _ in true }
        let before = model.settings.chargeLimit
        model.handle(url: try #require(URL(string: "plateau://limit/70")))
        #expect(model.settings.chargeLimit == before)
        #expect(model.lastActionMessage?.contains("System Settings → Battery") == true)
    }

}

@Suite("Schedule form hints")
@MainActor
struct ScheduleHintTests {
    func start(policy: WritePolicy, prefs: FakeMacOSLimit? = FakeMacOSLimit(state: 1, limit: 80)) -> AppModel {
        let mac = FakeMac(policy: policy, macOSLimit: prefs)
        var hooks = mac.hooks
        if let prefs { hooks.readSystemLimit = { prefs.limitReading } }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return model
    }

    /// Before a task is added, the form says what it would really do on this Mac.
    @Test func whereMacOSHoldsTheLimitALimitTaskWouldBeSkipped() {
        let model = start(policy: WritePolicy())
        #expect(model.scheduleHint(for: .setChargeLimit(70))?.contains("would be skipped") == true)
        #expect(model.perform(.setChargeLimit(70)).hasPrefix("Skipped"), "and perform agrees")
        #expect(model.scheduleHint(for: .dischargeTo(50))?.contains("would be skipped") == true)
        #expect(model.perform(.dischargeTo(50)).hasPrefix("Skipped"), "and perform agrees")
        #expect(model.scheduleHint(for: .startCalibration)?.hasPrefix("As things stand this would be skipped") == true)
    }

    @Test func whereMacOSsLimitIsSettableBelow50IsRaised() {
        let model = start(policy: WritePolicy(macOSChargeLimit: true))
        #expect(model.canSetMacOSLimit)
        #expect(model.scheduleHint(for: .setChargeLimit(30)) == "Plateau sets macOS's Charge Limit no lower than 50%, so this would set 50%.")
        #expect(model.scheduleHint(for: .setChargeLimit(70)) == nil)
        #expect(model.scheduleHint(for: .setChargeLimit(85)) == nil)
        #expect(model.limitInputRange.lowerBound == 50)
    }

    @Test func noHintWhenItWouldSimplyRun() {
        let model = start(policy: WritePolicy(adapterControl: true), prefs: nil)
        #expect(model.scheduleHint(for: .dischargeTo(50)) == nil)
    }
}

@Suite("Calibrate asks first")
@MainActor
struct CalibrationConfirmTests {
    /// The fake Mac must outlive the model: its hooks hold it unowned.
    func start() -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        return (mac, model)
    }

    /// Hours long and a full cycle of wear, so a button or the menu asks before starting.
    @Test func cancellingLeavesNothingStarted() {
        let (mac, model) = start()
        defer { withExtendedLifetime(mac) {} }
        var asked = 0
        model.confirmCalibration = { asked += 1; return false }
        model.run(.calibrate)
        #expect(asked == 1 && model.controller.calibration == nil)
        model.confirmCalibration = { asked += 1; return true }
        model.run(.calibrate)
        #expect(asked == 2 && model.controller.calibration != nil)
    }

    @Test func aBlockedCalibrationDoesntAsk() {
        let mac = FakeMac(policy: WritePolicy())
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        var asked = false
        model.confirmCalibration = { asked = true; return true }
        model.startCalibrationAfterConfirming()
        #expect(!asked && model.controller.calibration == nil)
        #expect(model.lastActionMessage?.hasPrefix("Calibration didn't start") == true)
    }
}
