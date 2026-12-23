import Foundation
import Testing

/// Once a reading is dropped, nothing reads "no reading" as "unplugged, nothing running".
@Suite("The battery can't be read")
@MainActor
struct BatteryUnreadableTests {
    final class Battery { var readable = true }

    func dropAfterADischarge(_ battery: Battery = Battery()) -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, powerMode: true))
        mac.level.percent = 70
        var hooks = mac.hooks
        let read = hooks.readBattery
        hooks.readBattery = { battery.readable ? read($0) : nil }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        mac.run(10, model: model)
        _ = model.startDischarge(to: 50)
        mac.run(5, model: model)
        #expect(model.chargerHeldOff)
        battery.readable = false
        mac.run(20, model: model)
        return (mac, model)
    }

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

    /// An old reading isn't shown as live.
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

    /// At a 20 s interval one failed read doesn't blank the readout.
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

    @Test func anUnreadableBatteryKeepsItsNoticeWhenAReplyArrives() {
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
        model.refreshHelper(force: true)
        #expect(model.batteryReadFailing && model.warnings.contains(AppModel.batteryUnreadableNotice))
    }

    /// The hardware is handed back when the reading goes, not at the watchdog.
    @Test func nothingIsShownAsRunning() {
        let (mac, model) = dropAfterADischarge()
        #expect(model.readingLost && model.snapshot == nil)
        #expect(model.requested.mode != .discharging, "not the last mode")
        #expect(!model.chargerHeldOff)
        #expect(!mac.chargerOff, "back on at once, so \"stopped\" is true")
        #expect(model.displayMode != .discharging, "the menu bar's mode isn't the last one either")
        #expect(!model.quickItems.contains { $0.action == .stopDischarge }, "the menu doesn't offer to stop what isn't running")
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(model.lastActionMessage?.contains("discharge") == true, "and it says the discharge stopped")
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

    /// Ten minutes on, after the helper's watchdog has acted, nothing has come back; nor does the old
    /// discharge when the battery reads again.
    @Test func theOldDischargeDoesntComeBackWithTheReading() {
        let battery = Battery()
        let (mac, model) = dropAfterADischarge(battery)
        mac.run(600, model: model)
        #expect(model.readingLost && !model.chargerHeldOff)
        #expect(model.displayMode != .discharging)
        #expect(!mac.chargerOff)
        battery.readable = true
        mac.run(20, model: model)
        #expect(!model.readingLost)
        #expect(!mac.chargerOff, "nothing switches it off again unasked")
        #expect(model.controller.manualDischargeTarget == nil)
    }

    /// With the link already in error when the reading goes, the reset still goes out, and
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

    /// Measured by what is drawn: the hand-back reset fails (helper down) and the reading
    /// returns while the helper still holds the charger off. The charger is drawn off throughout,
    /// never as on or unplugged.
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

    /// A limit lifted for a Top up is put back while the battery can't be read.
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

    /// A lift sent mid-charge and not yet shown, then the reading lost: still Plateau's to put back.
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

    /// Leaving the simulator, its reading doesn't stand in for the real battery's.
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

    /// The simulator isn't marked unreadable because the real battery was.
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
}
