import Foundation
import Testing

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func snap(_ pct: Int, plugged: Bool = true, temp: Double? = 30, full: Bool = false, amps: Int = 0) -> BatterySnapshot {
    BatterySnapshot(timestamp: t0, percent: pct, isPluggedIn: plugged, isCharging: false,
                    fullyCharged: full, amperageMA: amps, temperatureC: temp)
}

@Suite("Charge limit")
struct ChargeLimitTests {
    @Test func chargesBelowLimit() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 80
        let out = c.step(snap(60), settings: s, now: t0)
        #expect(out.allowCharging && out.adapterEnabled)
        #expect(out.mode == .charging)
    }

    @Test func holdsAtAndAboveLimit() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 80
        #expect(c.step(snap(80), settings: s, now: t0).allowCharging == false)
        let above = c.step(snap(90), settings: s, now: t0)
        #expect(!above.allowCharging && above.adapterEnabled, "above the limit without auto-discharge: pause, don't drain")
        #expect(above.mode == .holding)
    }

    @Test func limitIsClamped() {
        var s = ChargeSettings()
        s.chargeLimit = 5;   #expect(s.chargeLimit == 20)
        s.chargeLimit = 150; #expect(s.chargeLimit == 100)
    }

    @Test func limit100LetsMacOSManage() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 100
        #expect(c.step(snap(100, full: true), settings: s, now: t0).allowCharging)
    }

    @Test func unpluggedNeverDisablesAdapterAndReportsOnBattery() {
        let c = Harness(); let s = ChargeSettings()
        let out = c.step(snap(50, plugged: false), settings: s, now: t0)
        #expect(out.adapterEnabled)
        #expect(out.mode == .onBattery)
    }
}

@Suite("Sailing")
struct SailingTests {
    @Test func doesNotRechargeUntilBelowFloor() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.sailingEnabled = true; s.sailingRange = 5
        #expect(!c.step(snap(80), settings: s, now: t0).allowCharging)
        for p in [79, 77, 76] {
            let out = c.step(snap(p), settings: s, now: t0)
            #expect(!out.allowCharging, "should sail at \(p)%")
            #expect(out.mode == .sailing)
        }
        #expect(c.step(snap(75), settings: s, now: t0).allowCharging, "resumes at the floor")
        #expect(c.step(snap(78), settings: s, now: t0).allowCharging, "keeps charging up to the limit")
        #expect(!c.step(snap(80), settings: s, now: t0).allowCharging)
    }

    @Test func withoutSailingRechargesImmediately() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 80
        _ = c.step(snap(80), settings: s, now: t0)
        #expect(c.step(snap(79), settings: s, now: t0).allowCharging)
    }

    @Test func firstChargeBelowFloorIsNotBlocked() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.sailingEnabled = true; s.sailingRange = 10
        #expect(c.step(snap(77), settings: s, now: t0).allowCharging, "sailing only applies after reaching the limit")
    }
}

@Suite("Discharge and Top up")
struct DischargeTests {
    @Test func manualDischargeDisablesAdapterUntilTarget() throws {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 60
        try c.startDischarge(to: 60, current: snap(90))
        let d = c.step(snap(90), settings: s, now: t0)
        #expect(!d.adapterEnabled && !d.allowCharging && d.mode == .discharging)
        let done = c.step(snap(60), settings: s, now: t0)
        #expect(done.adapterEnabled && done.mode == .holding)
        #expect(c.manualDischargeTarget == nil)
    }

    @Test func dischargeRejectsTargetsBelowTheMinimum() {
        let c = Harness()
        for bad in [-5, 0, 9] {
            #expect(throws: ChargeController.CommandError.dischargeTargetTooLow) { try c.startDischarge(to: bad, current: snap(60)) }
        }
    }

    @Test func sleepAlwaysReenablesAdapter() throws {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 50
        try c.startDischarge(to: 50, current: snap(90))
        c.sleepPending = true
        let asleep = c.step(snap(90), settings: s, now: t0)
        #expect(asleep.adapterEnabled && !asleep.preventSleep)
        #expect(c.manualDischargeTarget == 50, "discharge resumes after wake")
        c.sleepPending = false
        #expect(!c.step(snap(90), settings: s, now: t0).adapterEnabled)
    }

    @Test func calibrationDischargePhasePausesForSleep() {
        let c = Harness(); let s = ChargeSettings()
        c.startCalibration(now: t0)
        _ = c.step(snap(100, full: true), settings: s, now: t0)
        c.sleepPending = true
        #expect(c.step(snap(70), settings: s, now: t0).adapterEnabled)
    }

    @Test func dischargeRejectsTargetAboveCurrent() {
        let c = Harness()
        #expect(throws: ChargeController.CommandError.dischargeTargetNotBelowCurrent) {
            try c.startDischarge(to: 70, current: snap(60))
        }
    }

    @Test func automaticDischargeAboveLimit() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 70; s.automaticDischarge = true
        #expect(!c.step(snap(85), settings: s, now: t0).adapterEnabled)
        #expect(c.step(snap(70), settings: s, now: t0).adapterEnabled)
    }

    @Test func unpluggedReadingWhileTheChargerIsHeldOffKeepsTheDischarge() throws {
        var c = ChargeController(); let s = ChargeSettings()
        try c.startDischarge(to: 50, current: snap(80))
        var r = snap(79); r.isPluggedIn = false
        let out = c.step(r, settings: s, now: t0, chargerHeldOff: true)
        #expect(out.mode == .discharging && !out.adapterEnabled)
        #expect(c.manualDischargeTarget == 50)
        // Sleep and the floor still win.
        c.sleepPending = true
        #expect(c.step(r, settings: s, now: t0, chargerHeldOff: true).adapterEnabled)
        #expect(c.manualDischargeTarget == 50, "paused for sleep, not cancelled (the app ticks before clearing the flag)")
        c.sleepPending = false
        var low = snap(9); low.isPluggedIn = false
        #expect(c.step(low, settings: s, now: t0, chargerHeldOff: true).adapterEnabled)
    }

    @Test func heldOffChargerDoesNotHideAnUnplugOnceTheChargerIsOn() {
        var c = ChargeController(); let s = ChargeSettings()
        var r = snap(70); r.isPluggedIn = false
        let out = c.step(r, settings: s, now: t0, chargerHeldOff: false)
        #expect(out.mode == .onBattery && out.adapterEnabled)
    }

    @Test func unpluggingCancelsDischargeAndTopUp() throws {
        let c = Harness(); let s = ChargeSettings()
        try c.startDischarge(to: 50, current: snap(90))
        c.startTopUp()
        _ = c.step(snap(90, plugged: false), settings: s, now: t0)
        #expect(c.manualDischargeTarget == nil && !c.topUpActive)
    }

    @Test func topUpChargesTo100ThenEndsOnUnplug() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 80
        c.startTopUp()
        let out = c.step(snap(85), settings: s, now: t0)
        #expect(out.allowCharging && out.mode == .topUp)
        _ = c.step(snap(95, plugged: false), settings: s, now: t0)
        #expect(!c.topUpActive)
        #expect(!c.step(snap(95), settings: s, now: t0).allowCharging, "previous limit is back")
    }

    @Test func topUpOverridesAutomaticDischarge() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 60; s.automaticDischarge = true
        c.startTopUp()
        #expect(c.step(snap(85), settings: s, now: t0).adapterEnabled)
    }
}

@Suite("Heat protection")
struct HeatTests {
    @Test func pausesAboveThresholdAndHoldsFiveMinutes() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 90; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        #expect(c.step(snap(50, temp: 34), settings: s, now: t0).allowCharging)
        let hot = c.step(snap(50, temp: 36), settings: s, now: t0)
        #expect(!hot.allowCharging && hot.mode == .heatPaused)
        // Cools within the window: still paused until 5 minutes pass.
        #expect(!c.step(snap(50, temp: 33), settings: s, now: t0 + 120).allowCharging)
        // After the window and cooled: charging resumes...
        #expect(c.step(snap(50, temp: 33), settings: s, now: t0 + 301).allowCharging)
        // ...and keeps going for at least 5 minutes even if it warms again.
        #expect(c.step(snap(50, temp: 37), settings: s, now: t0 + 400).allowCharging)
        // After the forced-charging window, the heat check applies again.
        #expect(!c.step(snap(50, temp: 37), settings: s, now: t0 + 602).allowCharging)
    }

    /// Macs with no pause switch (Mac16,7): heat protection switches the charger off instead, so the Mac
    /// runs from the battery and the charge stops.
    @Test func withoutAPauseSwitchHeatSwitchesTheChargerOff() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        let hot = c.step(snap(60, temp: 36, amps: 3000), settings: s, now: t0, heatByCharger: true)
        #expect(!hot.adapterEnabled && !hot.allowCharging && hot.mode == .heatPaused)
        #expect(hot.reason == "Battery at 36.0 °C is above 35 °C: running from the battery for 5 minutes")
        // With the charger off the battery reads as discharging: the pause holds for its window.
        #expect(!c.step(snap(59, plugged: false, temp: 34, amps: -2000), settings: s, now: t0 + 120,
                        chargerHeldOff: true, heatByCharger: true).adapterEnabled)
        // After the window and cooled: the charger comes back on.
        #expect(c.step(snap(59, plugged: false, temp: 33, amps: -2000), settings: s, now: t0 + 301,
                       chargerHeldOff: true, heatByCharger: true).adapterEnabled)
    }

    /// Under macOS's limit the battery can sit not charging (78% at an 80% limit): switching the charger
    /// off then would only drain it.
    @Test func withoutAPauseSwitchHeatActsOnlyOnARealCharge() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        let held = c.step(snap(78, temp: 36, amps: 0), settings: s, now: t0, heatByCharger: true)
        #expect(held.adapterEnabled && held.mode != .heatPaused)
    }

    @Test func withoutAPauseSwitchHeatNeverDrainsALowBattery() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        #expect(c.step(snap(20, temp: 36, amps: 3000), settings: s, now: t0, heatByCharger: true).adapterEnabled)
        // A pause that reaches the floor ends.
        let c2 = Harness()
        #expect(!c2.step(snap(25, temp: 36, amps: 3000), settings: s, now: t0, heatByCharger: true).adapterEnabled)
        #expect(c2.step(snap(20, plugged: false, temp: 36, amps: -2000), settings: s, now: t0 + 60,
                        chargerHeldOff: true, heatByCharger: true).adapterEnabled)
    }

    @Test func withoutAPauseSwitchSleepBringsTheChargerBack() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        #expect(!c.step(snap(60, temp: 36, amps: 3000), settings: s, now: t0, heatByCharger: true).adapterEnabled)
        c.setSleepPending(true)
        #expect(c.step(snap(60, plugged: false, temp: 36, amps: -2000), settings: s, now: t0 + 30,
                       chargerHeldOff: true, heatByCharger: true).adapterEnabled)
    }

    /// Heat wins over macOS charging past its limit on purpose: macOS only does that above the limit.
    @Test func withoutAPauseSwitchHeatWinsOverMacOSChargingToFull() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        let out = c.step(snap(85, temp: 40, amps: 3000), settings: s, now: t0, macOSChargingToFull: true, heatByCharger: true)
        #expect(!out.adapterEnabled && out.mode == .heatPaused)
    }

    /// A battery that stays warm (37 °C against 35 °C) under a steady load, for 10 hours. Running from the
    /// battery doesn't cool it, so the pause must not chain window after window down to the floor.
    @Test func withoutAPauseSwitchAWarmBatteryIsntRunDown() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        var pct = 60.0, chargerOn = true, switches = 0, lowest = 60.0
        for minute in 0..<600 {
            let held = !chargerOn
            let charging = chargerOn && pct < 80
            let reading = BatterySnapshot(timestamp: t0, percent: Int(pct), isPluggedIn: !held, isCharging: charging,
                                          fullyCharged: false, amperageMA: held ? -2000 : (charging ? 3000 : 0),
                                          temperatureC: 37)
            let out = c.step(reading, settings: s, now: t0 + Double(minute * 60), chargerHeldOff: held, heatByCharger: true)
            if out.adapterEnabled != chargerOn { switches += 1; chargerOn = out.adapterEnabled }
            pct += chargerOn ? (pct < 80 ? 0.6 : 0) : -0.4
            lowest = min(lowest, pct)
        }
        #expect(lowest >= 55, "lowest \(lowest)%")
        #expect(switches <= 80, "\(switches) charger switches")
        #expect(chargerOn, "at the limit, not charging: the charger stays on")
    }

    /// A pause saved before a quit (or left from Top up) that has ended doesn't switch the charger off
    /// when nothing is charging.
    @Test func withoutAPauseSwitchAnOldPauseDoesntSwitchTheChargerOff() {
        var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        let c = Harness(); c.heat = HeatProtection(); c.heat.phase = .paused(until: t0 - 3600)
        #expect(c.step(snap(79, temp: 37, amps: 0), settings: s, now: t0, heatByCharger: true).adapterEnabled)
        // A pause dated further ahead than one window (the clock was set back) doesn't count either.
        let c2 = Harness(); c2.heat.phase = .paused(until: t0 + 7200)
        #expect(c2.step(snap(79, temp: 37, amps: 0), settings: s, now: t0, heatByCharger: true).adapterEnabled)
    }

    /// A pause holds for its window although the battery may cool, or its temperature not read, meanwhile:
    /// the reason then says the battery was too warm, not that it is.
    @Test func withoutAPauseSwitchTheReasonStaysTrueWhileAPauseHolds() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        _ = c.step(snap(60, temp: 36, amps: 3000), settings: s, now: t0, heatByCharger: true)
        let warm = c.step(snap(59, plugged: false, temp: 36.5, amps: -2000), settings: s, now: t0 + 60,
                          chargerHeldOff: true, heatByCharger: true)
        #expect(warm.reason == "Battery at 36.5 °C is above 35 °C: running from the battery for 5 minutes")
        let cooled = c.step(snap(59, plugged: false, temp: 33.5, amps: -2000), settings: s, now: t0 + 120,
                            chargerHeldOff: true, heatByCharger: true)
        #expect(cooled.mode == .heatPaused)
        #expect(cooled.reason == "Battery was above 35 °C: running from the battery for 5 minutes")
        let unread = c.step(snap(59, plugged: false, temp: nil, amps: -2000), settings: s, now: t0 + 180,
                            chargerHeldOff: true, heatByCharger: true)
        #expect(unread.mode == .heatPaused)
        #expect(unread.reason == "Battery was above 35 °C: running from the battery for 5 minutes")
    }

    @Test func withoutAPauseSwitchAMissingReadingDoesntEndAPause() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        #expect(!c.step(snap(60, temp: 36, amps: 3000), settings: s, now: t0, heatByCharger: true).adapterEnabled)
        #expect(!c.step(snap(59, plugged: false, temp: nil, amps: -2000), settings: s, now: t0 + 60,
                        chargerHeldOff: true, heatByCharger: true).adapterEnabled)
    }

    /// After the floor ends a pause, a new one waits for 25%, so the charger doesn't flip at 21%.
    @Test func withoutAPauseSwitchAfterTheFloorANewPauseWaitsFor25() {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        #expect(c.step(snap(24, temp: 37, amps: 3000), settings: s, now: t0, heatByCharger: true).adapterEnabled)
        #expect(!c.step(snap(25, temp: 37, amps: 3000), settings: s, now: t0 + 60, heatByCharger: true).adapterEnabled)
    }

    /// The app passes heat protection as off while it can't act: no reply from the helper for a moment, or
    /// the first reading after a relaunch, before the helper's first reply. The charging window after a
    /// pause still holds when it can act again, so a moment like that doesn't start the next pause early.
    @Test func withoutAPauseSwitchAChargingWindowOutlastsAMomentWhenHeatProtectionCantAct() {
        let c = Harness(); var on = ChargeSettings()
        on.chargeLimit = 80; on.heatProtectionEnabled = true; on.maxTemperatureC = 35
        var off = on; off.heatProtectionEnabled = false
        #expect(!c.step(snap(60, temp: 37, amps: 3000), settings: on, now: t0, heatByCharger: true).adapterEnabled)
        #expect(c.step(snap(58, plugged: false, temp: 37, amps: -2000), settings: on, now: t0 + 300,
                       chargerHeldOff: true, heatByCharger: true).adapterEnabled, "the pause's 5 minutes are up")
        #expect(c.step(snap(58, temp: 37, amps: 3000), settings: off, now: t0 + 330).adapterEnabled)
        #expect(c.step(snap(58, temp: 37, amps: 3000), settings: on, now: t0 + 340, heatByCharger: true).adapterEnabled,
                "the charging window still holds")
        #expect(!c.step(snap(60, temp: 37, amps: 3000), settings: on, now: t0 + 600, heatByCharger: true).adapterEnabled,
                "the next pause, once the window is over")
    }

    /// Heat protection switched off, or unable to act for a moment, mid-pause: the charger comes back at
    /// once, and a charging window follows, as it follows any pause.
    @Test func withoutAPauseSwitchAPauseCutShortIsFollowedByAChargingWindow() {
        let c = Harness(); var on = ChargeSettings()
        on.chargeLimit = 80; on.heatProtectionEnabled = true; on.maxTemperatureC = 35
        var off = on; off.heatProtectionEnabled = false
        #expect(!c.step(snap(60, temp: 37, amps: 3000), settings: on, now: t0, heatByCharger: true).adapterEnabled)
        #expect(c.step(snap(59, plugged: false, temp: 37, amps: -2000), settings: off, now: t0 + 60,
                       chargerHeldOff: true).adapterEnabled, "the charger comes back at once")
        #expect(c.step(snap(59, temp: 37, amps: 3000), settings: on, now: t0 + 70, heatByCharger: true).adapterEnabled,
                "no fresh pause straight after")
        #expect(!c.step(snap(61, temp: 37, amps: 3000), settings: on, now: t0 + 360, heatByCharger: true).adapterEnabled)
    }

    /// A discharge started by hand during a heat pause runs to its target. The charging window that follows
    /// a pause comes after it, before any new pause, however long the discharge took.
    @Test func withoutAPauseSwitchADischargeStartedMidPauseIsFollowedByAChargingWindow() throws {
        let c = Harness(); var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        #expect(!c.step(snap(60, temp: 37, amps: 3000), settings: s, now: t0, heatByCharger: true).adapterEnabled)
        try c.startDischarge(to: 55, current: snap(60))
        #expect(c.step(snap(58, plugged: false, temp: 37, amps: -2000), settings: s, now: t0 + 400,
                       chargerHeldOff: true, heatByCharger: true).mode == .discharging)
        #expect(c.step(snap(55, plugged: false, temp: 37, amps: -2000), settings: s, now: t0 + 800,
                       chargerHeldOff: true, heatByCharger: true).adapterEnabled, "at its target the charger comes back")
        #expect(c.step(snap(55, temp: 37, amps: 3000), settings: s, now: t0 + 810, heatByCharger: true).adapterEnabled,
                "a charging window, not a new pause")
    }

    /// A battery that stays warm under a heavy load: 2% a minute out of it while the charger is off (120 W
    /// from this Mac's 100 Wh battery), 0.5% a minute into it while the charger is on. The battery gauge
    /// refreshes the charge once a minute (SAFETY §1), and Plateau reads it every 5 s (the default) or every
    /// 20 s (the slowest setting), at any offset from the gauge's refresh. No reading is 20% or below.
    @Test func withoutAPauseSwitchAHeavyLoadNeverTakesTheBatteryTo20() {
        var s = ChargeSettings()
        s.chargeLimit = 80; s.heatProtectionEnabled = true; s.maxTemperatureC = 35
        var lowest: [String: Int] = [:]
        for every in [5, 20] {
            for offset in 0..<every {
                for start in 0..<20 {
                    let c = Harness()
                    var pct = 60 + Double(start) / 20, chargerOn = true, gauge = 60, low = 100
                    for second in 0..<(3 * 3600) {
                        if second % 60 == 0 { gauge = Int(pct); low = min(low, gauge) }
                        if second % every == offset {
                            let held = !chargerOn
                            let charging = chargerOn && pct < 80
                            let reading = BatterySnapshot(timestamp: t0, percent: gauge, isPluggedIn: !held, isCharging: charging,
                                                          fullyCharged: false, amperageMA: held ? -9000 : (charging ? 2000 : 0),
                                                          temperatureC: 38)
                            chargerOn = c.step(reading, settings: s, now: t0 + Double(second), chargerHeldOff: held,
                                               heatByCharger: true).adapterEnabled
                        }
                        pct += (chargerOn ? (pct < 80 ? 0.5 : 0) : -2) / 60
                    }
                    if low <= ChargeController.heatChargerFloor {
                        lowest["every \(every) s, \(offset) s after the gauge, from \(60 + Double(start) / 20)%"] = low
                    }
                }
            }
        }
        #expect(lowest.isEmpty, "read \(lowest.count) ways, the battery read 20% or below: \(lowest.sorted { $0.key < $1.key }.prefix(3))")
    }

    @Test func extendsPauseWhileStillHot() {
        let h = HeatHarness()
        #expect(h.shouldPause(temperature: 40, threshold: 35, enabled: true, now: t0))
        #expect(h.shouldPause(temperature: 40, threshold: 35, enabled: true, now: t0 + 301))
        #expect(h.pausedUntil == t0 + 601)
    }

    @Test func missingSensorNeverBlocks() {
        let h = HeatHarness()
        #expect(!h.shouldPause(temperature: nil, threshold: 35, enabled: true, now: t0))
    }

    @Test func disabledNeverBlocks() {
        let h = HeatHarness()
        #expect(!h.shouldPause(temperature: 60, threshold: 35, enabled: false, now: t0))
    }
}

@Suite("Sleep")
struct SleepLEDTests {
    @Test func stopChargingWhenSleeping() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 80; s.stopChargingWhenSleeping = true
        c.sleepPending = true
        let out = c.step(snap(60), settings: s, now: t0)
        #expect(!out.allowCharging && out.mode == .sleepPaused)
        c.sleepPending = false
        #expect(c.step(snap(60), settings: s, now: t0).allowCharging)
    }

    @Test func preventSleepOnlyWhileChargingTowardLimit() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 80; s.preventSleepUntilLimit = true
        #expect(c.step(snap(60), settings: s, now: t0).preventSleep)
        #expect(!c.step(snap(80), settings: s, now: t0).preventSleep)
        #expect(!c.step(snap(60, plugged: false), settings: s, now: t0).preventSleep)
    }
}

@Suite("Calibration")
struct CalibrationTests {
    /// Unplugged in a charge step ("plug in to continue"), the Mac may sleep: it would otherwise stay
    /// awake on the battery until it ran flat.
    @Test func unpluggedItDoesntKeepTheMacAwake() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 80
        c.startCalibration(now: t0)
        #expect(c.step(snap(85), settings: s, now: t0).preventSleep)
        #expect(!c.step(snap(85, plugged: false), settings: s, now: t0 + 60).preventSleep)
    }

    /// A charge step stuck for hours (something else stops it short of 100%) lets the Mac sleep again.
    @Test func aStalledRunLetsTheMacSleep() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 80
        c.startCalibration(now: t0)
        #expect(!c.step(snap(90), settings: s, now: t0 + CalibrationRun.stallInterval + 60).preventSleep)
    }

    @Test func walksAllFourPhases() {
        let c = Harness(); var s = ChargeSettings(); s.chargeLimit = 80
        c.startCalibration(now: t0)
        var out = c.step(snap(85), settings: s, now: t0)
        #expect(out.allowCharging && out.adapterEnabled && c.calibration?.phase == .chargeToFull)
        out = c.step(snap(100, full: true), settings: s, now: t0 + 3600)
        #expect(!out.adapterEnabled && c.calibration?.phase == .dischargeToLow)
        out = c.step(snap(40), settings: s, now: t0 + 7200)
        #expect(!out.adapterEnabled, "keeps draining while plugged in")
        out = c.step(snap(10), settings: s, now: t0 + 9000)
        #expect(out.allowCharging && c.calibration?.phase == .rechargeToFull)
        out = c.step(snap(100, full: true), settings: s, now: t0 + 14000)
        #expect(!out.adapterEnabled && c.calibration?.phase == .returnToLimit)
        out = c.step(snap(80), settings: s, now: t0 + 16000)
        #expect(c.calibration == nil && c.lastCalibrationCompleted == t0 + 16000)
        #expect(out.adapterEnabled && !out.allowCharging, "returns to normal limit control")
    }

    @Test func notFullUntilChargingStops() {
        let c = Harness(); let s = ChargeSettings()
        c.startCalibration(now: t0)
        _ = c.step(snap(100, full: false, amps: 900), settings: s, now: t0)
        #expect(c.calibration?.phase == .chargeToFull, "100% but still drawing current is not full")
    }

    @Test func heatProtectionIgnoredDuringCalibration() {
        let c = Harness(); var s = ChargeSettings(); s.heatProtectionEnabled = true
        c.startCalibration(now: t0)
        #expect(c.step(snap(50, temp: 45), settings: s, now: t0).allowCharging)
    }

    @Test func detectsStall() {
        let run = CalibrationRun(startedAt: t0)
        #expect(!run.isStalled(now: t0 + 3600))
        #expect(run.isStalled(now: t0 + 5 * 3600))
    }
}

// #expect can't evaluate mutating calls inline, so tests drive the value types through
// small reference wrappers.
@dynamicMemberLookup
final class Harness {
    var c = ChargeController()
    subscript<T>(dynamicMember kp: WritableKeyPath<ChargeController, T>) -> T {
        get { c[keyPath: kp] }
        set { c[keyPath: kp] = newValue }
    }
    func step(_ s: BatterySnapshot, settings: ChargeSettings, now: Date, chargerHeldOff: Bool = false,
              macOSChargingToFull: Bool = false, heatByCharger: Bool = false) -> ControlOutput {
        c.step(s, settings: settings, now: now, chargerHeldOff: chargerHeldOff, macOSChargingToFull: macOSChargingToFull,
               heatByCharger: heatByCharger)
    }
    func setSleepPending(_ on: Bool) { c.sleepPending = on }
    func startDischarge(to t: Int, current: BatterySnapshot) throws { try c.startDischarge(to: t, current: current) }
    func startTopUp() { c.startTopUp() }
    func startCalibration(now: Date) { c.startCalibration(now: now) }
}

final class HeatHarness {
    var h = HeatProtection()
    var pausedUntil: Date? { h.pausedUntil }
    func shouldPause(temperature: Double?, threshold: Double, enabled: Bool, now: Date) -> Bool {
        h.shouldPause(temperature: temperature, threshold: threshold, enabled: enabled, now: now)
    }
}
