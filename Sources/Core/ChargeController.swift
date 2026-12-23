import Foundation

/// The decision engine. Pure: given a battery reading, settings and the time, it says what the
/// hardware should do. It never touches hardware itself, so every rule is unit-testable.
public struct ChargeController: Codable, Equatable, Sendable {
    public var manualDischargeTarget: Int?
    public var topUpActive = false
    public var sailingLatched = false
    public var heat = HeatProtection()
    public var calibration: CalibrationRun?
    public var lastCalibrationCompleted: Date?
    /// Set by the app right before system sleep, cleared on wake.
    public var sleepPending = false
    /// Macs where only macOS's Charge Limit stops charging: the limit it had before Plateau lifted it
    /// to 100% for Top up or calibration. Saved, so a relaunch still puts it back.
    public var macOSLimitLiftedFrom: Int?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case manualDischargeTarget, topUpActive, sailingLatched, heat, calibration, lastCalibrationCompleted,
             sleepPending, macOSLimitLiftedFrom
    }

    /// Field by field: a state saved by an older or newer Plateau still loads, and one field that no
    /// longer decodes falls back to its default instead of losing the rest (above all the lifted-limit
    /// record, which is what puts macOS's limit back after a relaunch).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        manualDischargeTarget = field(.manualDischargeTarget, nil as Int?)
        topUpActive = field(.topUpActive, false)
        sailingLatched = field(.sailingLatched, false)
        heat = field(.heat, HeatProtection())
        calibration = field(.calibration, nil as CalibrationRun?)
        lastCalibrationCompleted = field(.lastCalibrationCompleted, nil as Date?)
        sleepPending = field(.sleepPending, false)
        macOSLimitLiftedFrom = field(.macOSLimitLiftedFrom, nil as Int?)
    }

    // MARK: Commands

    /// Lowest level a discharge (manual, automatic or scheduled) may aim for.
    public static let minimumDischargeTarget = 10
    /// Heat protection on the charger switch never runs the battery down to this or below.
    public static let heatChargerFloor = 20
    /// A pause on the charger switch ends at a reading this many points above the floor, not at the floor.
    /// The battery gauge refreshes the charge about once a minute (SAFETY §1) and Plateau acts on it up to an
    /// update interval later (20 s at the slowest), so the battery keeps draining for up to 80 s after the
    /// last reading above this. Three points cover a drain of up to 2% a minute (120 W from a 100 Wh battery)
    /// at any update interval, with room to spare.
    public static let heatChargerFloorMargin = 3
    /// A new heat pause on the charger switch needs at least this charge, so the floor has a margin.
    public static let heatChargerStart = 25
    /// At least this many mA into the battery counts as a real charge for heat protection on the charger.
    public static let heatChargingMA = 100

    public enum CommandError: Error, Equatable, CustomStringConvertible {
        case dischargeTargetNotBelowCurrent
        case dischargeTargetTooLow
        public var description: String {
            switch self {
            case .dischargeTargetNotBelowCurrent: return "Discharge target must be below the current charge."
            case .dischargeTargetTooLow: return "Discharge target must be at least \(ChargeController.minimumDischargeTarget)%."
            }
        }
    }

    public mutating func startDischarge(to target: Int, current: BatterySnapshot) throws {
        guard target >= Self.minimumDischargeTarget else { throw CommandError.dischargeTargetTooLow }
        guard target < current.percent else { throw CommandError.dischargeTargetNotBelowCurrent }
        manualDischargeTarget = target
    }

    public mutating func stopDischarge() { manualDischargeTarget = nil }

    public mutating func startTopUp() { topUpActive = true; manualDischargeTarget = nil }
    public mutating func stopTopUp() { topUpActive = false }

    public mutating func startCalibration(now: Date, lowTarget: Int = 10) {
        manualDischargeTarget = nil
        topUpActive = false
        heat.phase = .idle
        calibration = CalibrationRun(startedAt: now, lowTarget: lowTarget)
    }

    public mutating func stopCalibration() { calibration = nil }

    // MARK: Decision

    /// - Parameter chargerHeldOff: true when Plateau has the charger switched off right now, as confirmed
    ///   by the helper (or the simulator), not merely requested. On some Macs (Mac16,7, seen 2026-12-17)
    ///   macOS then reports the charger as unplugged, which is indistinguishable from a real unplug. So
    ///   while the charger is held off, an "unplugged" reading is treated as "still plugged in": otherwise
    ///   a discharge would cancel itself on the next reading, or switch the charger off and on every tick.
    ///   The cost: a real unplug during a discharge isn't noticed; the discharge carries on from the
    ///   battery to its target (never below the floor), then the charger is switched back on.
    /// - Parameter macOSChargingToFull: macOS is charging past its own limit on purpose
    ///   (`MacOSFullChargeWatch`). Automatic discharge waits instead of undoing it, and the reason says so.
    /// - Parameter heatByCharger: this Mac has no pause switch, so heat protection stops the charge by
    ///   switching the charger off (the Mac runs from the battery). Only on a real charge, never at
    ///   `heatChargerFloor` or below (it ends `heatChargerFloorMargin` above it), and the guard below brings
    ///   the charger back for sleep.
    public mutating func step(_ reading: BatterySnapshot, settings: ChargeSettings, now: Date,
                              chargerHeldOff: Bool = false, macOSChargingToFull: Bool = false,
                              heatByCharger: Bool = false) -> ControlOutput {
        var s = reading
        if chargerHeldOff && !s.isPluggedIn { s.isPluggedIn = true }
        var out = decide(s, settings: settings, now: now, macOSChargingToFull: macOSChargingToFull, heatByCharger: heatByCharger)
        // Never request running from battery on the charger while asleep (nothing can supervise it)
        // or at/below the discharge floor. Discharge and calibration resume on wake.
        if !out.adapterEnabled && (sleepPending || s.percent <= Self.minimumDischargeTarget - 1) {
            out.adapterEnabled = true
            out.preventSleep = false
            out.reason += sleepPending ? " (paused for sleep)" : " (stopped at the floor)"
        }
        return out
    }

    private mutating func decide(_ s: BatterySnapshot, settings: ChargeSettings, now: Date,
                                 macOSChargingToFull: Bool = false, heatByCharger: Bool = false) -> ControlOutput {
        // 1. Calibration overrides everything else (heat protection and sailing are paused).
        if var run = calibration {
            let out = run.step(s, limit: settings.chargeLimit, now: now)
            if run.isFinished {
                calibration = nil
                lastCalibrationCompleted = now
            } else {
                calibration = run
                return out
            }
        }

        // 2. Unplugged: Top up and manual discharge end; keep the inhibit state consistent with the
        //    limit so re-plugging doesn't charge past it before the next tick.
        if !s.isPluggedIn {
            topUpActive = false
            manualDischargeTarget = nil
        }

        let limit = topUpActive ? 100 : settings.chargeLimit

        // A heat pause on the charger switch, and the charging window after it, hold the charger for their
        // few minutes: automatic discharge waits for them. Otherwise a pause during macOS's charge to full
        // (nothing charges while the charger is off) would read as the charge having stopped, and the
        // discharge would undo it.
        let heatHoldsCharger = heatByCharger && settings.heatProtectionEnabled && heat.isRunning(at: now)

        // 3. Discharge (manual, or automatic when above the limit).
        if s.isPluggedIn {
            if let target = manualDischargeTarget {
                if s.percent > target {
                    return dischargeOutput(target: target, settings: settings, manual: true)
                }
                manualDischargeTarget = nil
            }
            if settings.automaticDischarge && !topUpActive && !macOSChargingToFull && !heatHoldsCharger
                && s.percent > max(limit, Self.minimumDischargeTarget) {
                return dischargeOutput(target: limit, settings: settings, manual: false)
            }
        }

        // 4. Charge limit with optional sailing hysteresis.
        var allow: Bool
        var mode: ControlMode
        var reason: String
        if limit >= 100 {
            sailingLatched = false
            allow = true
            if topUpActive {
                mode = s.isFull ? .full : .topUp
                reason = "Charging to 100% once, until you unplug"
            } else {
                mode = s.isFull ? .full : .charging
                reason = "The limit is 100%, so macOS manages charging"
            }
        } else if s.percent >= limit {
            sailingLatched = true
            allow = false
            mode = .holding
            reason = "At the \(limit)% limit, running from the charger"
        } else if settings.sailingEnabled && sailingLatched && s.percent > settings.sailingFloor {
            allow = false
            mode = .sailing
            reason = "Sailing, charging resumes below \(settings.sailingFloor)%"
        } else {
            sailingLatched = false
            allow = true
            mode = .charging
            reason = "Charging to \(limit)%"
        }

        // 5. Sleep and heat can only pause charging, never force it.
        if allow && sleepPending && settings.stopChargingWhenSleeping {
            allow = false
            mode = .sleepPaused
            reason = "Charging paused for sleep"
        }
        // On the charger switch a pause starts only on a real charge (under macOS's limit the battery can
        // sit not charging) and from `heatChargerStart`; once started, it holds for its window, then the
        // charger comes back for a window. It also acts above the limit, where macOS charges to full.
        if heatByCharger { heat.endPauseIfOver(now: now) }
        let heatMayStart = !heatByCharger || heat.isPaused(at: now)
            || (s.percent >= Self.heatChargerStart && (s.isCharging || s.amperageMA >= Self.heatChargingMA))
        if (allow || heatByCharger) && heatMayStart
            && heat.shouldPause(temperature: s.temperatureC, threshold: settings.maxTemperatureC,
                                enabled: settings.heatProtectionEnabled, now: now, extendWhileHot: !heatByCharger) {
            // A pause holds for its window: by now the battery may have cooled, or its temperature not read.
            let threshold = Int(settings.maxTemperatureC)
            let why = s.temperatureC.flatMap { t in
                t > settings.maxTemperatureC ? "Battery at \(String(format: "%.1f", t)) °C is above \(threshold) °C" : nil
            } ?? "Battery was above \(threshold) °C"
            if heatByCharger {
                if s.isPluggedIn && s.percent > Self.heatChargerFloor + Self.heatChargerFloorMargin {
                    // Heat wins over macOS charging past its limit, and over the limit's own words.
                    return ControlOutput(allowCharging: false, adapterEnabled: false, preventSleep: false,
                                         mode: .heatPaused,
                                         reason: "\(why): running from the battery for \(Int(heat.window / 60)) minutes")
                }
                // Down to the floor's margin (or unplugged): the charger stays on for a window.
                heat.phase = .forcedCharging(until: now.addingTimeInterval(heat.window))
            } else {
                allow = false
                mode = .heatPaused
                reason = why
            }
        }

        if macOSChargingToFull && s.isPluggedIn && limit < 100 {
            // Only on Macs where macOS's limit is the limit: Plateau has nothing to pause, so it says
            // what macOS is doing rather than claiming "holding".
            allow = true
            mode = s.isFull ? .full : .charging
            reason = "macOS is charging past its \(limit)% limit to 100%"
        }

        if !s.isPluggedIn {
            mode = .onBattery
            reason = "Running on battery"
        }

        let preventSleep = settings.preventSleepUntilLimit && s.isPluggedIn && allow && limit < 100 && mode == .charging
        return ControlOutput(allowCharging: allow, adapterEnabled: true,
                             preventSleep: preventSleep, mode: mode, reason: reason)
    }

    private func dischargeOutput(target: Int, settings: ChargeSettings, manual: Bool) -> ControlOutput {
        ControlOutput(allowCharging: false, adapterEnabled: false,
                      preventSleep: settings.preventSleepUntilLimit,
                      mode: .discharging,
                      reason: manual ? "Discharging to \(target)%" : "Automatic discharge to the \(target)% limit")
    }
}
