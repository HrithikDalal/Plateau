import Foundation
import Testing

/// End-to-end scenarios: the controller drives a simulated battery over hours of simulated time.
/// No hardware is touched.
@Suite("Simulated scenarios")
struct ScenarioTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func run(_ battery: inout SimulatedBattery, _ controller: inout ChargeController,
                     _ settings: ChargeSettings, hours: Double, tick: TimeInterval = 30, confirmHeldOff: Bool = true,
                     each: (BatterySnapshot, ControlOutput, ChargeController) -> Void = { _, _, _ in }) -> Date {
        var now = start
        let steps = Int(hours * 3600 / tick)
        for _ in 0..<steps {
            let s = battery.snapshot(at: now)
            let out = controller.step(s, settings: settings, now: now, chargerHeldOff: battery.chargerHeldOff && confirmHeldOff)
            battery.apply(out)
            each(s, out, controller)
            battery.advance(seconds: tick)
            now += tick
        }
        return now
    }

    @Test func overnightPluggedInStaysAtLimit() {
        var b = SimulatedBattery(charge: 35, pluggedIn: true)
        var c = ChargeController(); var s = ChargeSettings(); s.chargeLimit = 80
        var maxSeen = 0
        _ = run(&b, &c, s, hours: 10) { snap, _, _ in maxSeen = max(maxSeen, snap.percent) }
        #expect(maxSeen <= 81, "overshoot of at most one tick's worth")
        #expect(b.charge >= 78)
    }

    @Test func sailingKeepsChargeInBandWithFewChargeCycles() {
        var b = SimulatedBattery(charge: 80, pluggedIn: true)
        b.systemLoadW = 9
        var c = ChargeController(); var s = ChargeSettings()
        s.chargeLimit = 80; s.sailingEnabled = true; s.sailingRange = 5
        var transitions = 0; var last: Bool?; var minSeen = 100
        // Alternate 1 h unplugged / 1 h plugged to create small drains.
        var now = start
        for hour in 0..<12 {
            b.pluggedIn = hour % 2 == 1
            for _ in 0..<120 {
                let snap = b.snapshot(at: now)
                let out = c.step(snap, settings: s, now: now, chargerHeldOff: b.chargerHeldOff)
                b.apply(out)
                if snap.isPluggedIn {
                    if let l = last, l != out.allowCharging { transitions += 1 }
                    last = out.allowCharging
                    minSeen = min(minSeen, snap.percent)
                }
                b.advance(seconds: 30)
                now += 30
            }
        }
        #expect(b.charge <= 81)
        #expect(transitions < 20, "no micro-charging flapping")
    }

    @Test func heatProtectionKeepsTemperatureBounded() {
        var b = SimulatedBattery(charge: 20, pluggedIn: true, temperatureC: 30)
        b.ambientC = 30; b.chargeRateW = 60      // hot room + fast charger
        var c = ChargeController(); var s = ChargeSettings()
        s.chargeLimit = 90; s.heatProtectionEnabled = true; s.maxTemperatureC = 38
        var paused = 0; var maxTemp = 0.0
        _ = run(&b, &c, s, hours: 3) { snap, out, _ in
            if out.mode == .heatPaused { paused += 1 }
            maxTemp = max(maxTemp, snap.temperatureC ?? 0)
        }
        #expect(paused > 0, "heat protection engaged")
        #expect(maxTemp < 44, "temperature stayed near the threshold (got \(maxTemp))")
    }

    @Test func fullCalibrationCompletes() {
        var b = SimulatedBattery(charge: 70, pluggedIn: true)
        b.systemLoadW = 25   // speeds up the discharge phases
        var c = ChargeController(); var s = ChargeSettings(); s.chargeLimit = 80
        c.startCalibration(now: start)
        var phases: [CalibrationRun.Phase] = []
        _ = run(&b, &c, s, hours: 14) { _, _, ctl in
            if let p = ctl.calibration?.phase, phases.last != p { phases.append(p) }
        }
        #expect(phases == [.chargeToFull, .dischargeToLow, .rechargeToFull, .returnToLimit])
        #expect(c.calibration == nil && c.lastCalibrationCompleted != nil)
        #expect(abs(b.charge - 80) < 3)
    }

    @Test func dischargeWhilePluggedInReachesTarget() throws {
        var b = SimulatedBattery(charge: 95, pluggedIn: true)
        b.systemLoadW = 20
        var c = ChargeController(); var s = ChargeSettings(); s.chargeLimit = 60
        try c.startDischarge(to: 60, current: b.snapshot(at: start))
        _ = run(&b, &c, s, hours: 4)
        #expect(b.charge >= 58 && b.charge <= 61)
        #expect(b.lastOutput.adapterEnabled, "adapter re-enabled after discharge")
    }

    // MARK: macOS reports "unplugged" while the charger is switched off (Mac16,7, 2026-12-17)

    @Test func withoutTheConfirmedChargerStateADischargeCancelsItself() throws {
        // The bug this guards against: on this Mac a switched-off charger reads as unplugged, and the
        // controller used to take that as a real unplug.
        var b = SimulatedBattery(charge: 95, pluggedIn: true)
        b.systemLoadW = 20
        var c = ChargeController(); var s = ChargeSettings(); s.chargeLimit = 60
        try c.startDischarge(to: 60, current: b.snapshot(at: start))
        _ = run(&b, &c, s, hours: 1, confirmHeldOff: false)
        #expect(c.manualDischargeTarget == nil, "cancelled by its own switched-off charger")
        #expect(b.charge > 90)
    }

    @Test func automaticDischargeSwitchesTheChargerOffOnceAndBackOnce() {
        var b = SimulatedBattery(charge: 95, pluggedIn: true)
        b.systemLoadW = 20
        var c = ChargeController(); var s = ChargeSettings(); s.chargeLimit = 60; s.automaticDischarge = true
        var switches = 0; var last: Bool? = true   // the charger starts on
        _ = run(&b, &c, s, hours: 4) { _, out, _ in
            if let l = last, l != out.adapterEnabled { switches += 1 }
            last = out.adapterEnabled
        }
        #expect(switches == 2, "off once, back on once (got \(switches))")
        #expect(b.charge >= 58 && b.charge <= 61)

        // Without the confirmed state the charger is switched off and on every tick.
        var b2 = SimulatedBattery(charge: 95, pluggedIn: true)
        b2.systemLoadW = 20
        var c2 = ChargeController(); var flaps = 0; var last2: Bool?
        _ = run(&b2, &c2, s, hours: 1, confirmHeldOff: false) { _, out, _ in
            if let l = last2, l != out.adapterEnabled { flaps += 1 }
            last2 = out.adapterEnabled
        }
        #expect(flaps > 50, "flapping reproduced without the fix (got \(flaps))")
    }

    @Test func realUnplugDuringADischargeCarriesOnToTheTargetThenRestoresTheCharger() throws {
        // Indistinguishable from the switched-off charger, so the discharge carries on from the battery.
        var b = SimulatedBattery(charge: 90, pluggedIn: true)
        b.systemLoadW = 20
        var c = ChargeController(); var s = ChargeSettings(); s.chargeLimit = 80
        try c.startDischarge(to: 70, current: b.snapshot(at: start))
        var minSeen = 100
        var now = start
        for i in 0..<480 {
            if i == 20 { b.pluggedIn = false }
            let snap = b.snapshot(at: now)
            let out = c.step(snap, settings: s, now: now, chargerHeldOff: b.chargerHeldOff)
            b.apply(out)
            minSeen = min(minSeen, Int(b.charge))
            b.advance(seconds: 30); now += 30
            if c.manualDischargeTarget == nil { break }
        }
        #expect(c.manualDischargeTarget == nil)
        #expect(b.lastOutput.adapterEnabled, "charger switched back on at the target")
        #expect(minSeen >= 68)
        let after = b.snapshot(at: now)
        #expect(!after.isPluggedIn, "now that the charger is on again, the real unplug shows")
        let out = c.step(after, settings: s, now: now, chargerHeldOff: b.chargerHeldOff)
        #expect(out.mode == .onBattery && out.adapterEnabled)
    }
}
