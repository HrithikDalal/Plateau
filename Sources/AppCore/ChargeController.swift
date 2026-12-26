import Foundation

/// The decision engine. Pure: given a battery reading, settings and the time, it says what the
/// hardware should do. It never touches hardware itself, so every rule is unit-testable.
public struct ChargeController: Codable, Equatable, Sendable {
    public var manualDischargeTarget: Int?
    public var topUpActive = false
    public var heat = HeatProtection()
    public var calibration: CalibrationRun?
    public var lastCalibrationCompleted: Date?
    /// Set by the app right before system sleep, cleared on wake.
    public var sleepPending = false
    /// Macs where only macOS's Charge Limit stops charging: the limit it had before Plateau changed it for
    /// a while: to 100% for Top up or calibration, down to the charge for a pause. Saved, so a relaunch
    /// still puts it back.
    public var macOSLimitLiftedFrom: Int?
    /// The temporary limit Plateau sent last while `macOSLimitLiftedFrom` is set. Nil in a state saved
    /// before pauses existed: 100.
    public var macOSLimitLiftedTo: Int?
    /// What macOS's preferences held before `macOSLimitLiftedTo` was sent, until a reply shows that it's
    /// there: until then either value may be. See MacOSLimitLift.swift.
    public var macOSLimitLiftedBefore: Int?
    /// Pause charging: where charging stops until it's resumed. Fixed when the pause starts: one that
    /// followed the charge would be sent again at every percent, and macOS, which takes a new limit only
    /// at the next percent, would never catch up with it.
    public private(set) var pausedAt: Int?
    /// The same for a heat pause that holds macOS's limit; nil for one on the charger switch.
    public private(set) var heatHoldAt: Int?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case manualDischargeTarget, topUpActive, heat, calibration, lastCalibrationCompleted,
             sleepPending, macOSLimitLiftedFrom, macOSLimitLiftedTo, macOSLimitLiftedBefore,
             pausedAt, heatHoldAt
    }

    /// Field by field: a state saved by an older or newer Plateau still loads, and one field that no
    /// longer decodes falls back to its default instead of losing the rest (above all the lifted-limit
    /// record, which is what puts macOS's limit back after a relaunch). `sailingLatched`, from before
    /// the pause key went, is ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        manualDischargeTarget = field(.manualDischargeTarget, nil as Int?)
        topUpActive = field(.topUpActive, false)
        heat = field(.heat, HeatProtection())
        calibration = field(.calibration, nil as CalibrationRun?)
        lastCalibrationCompleted = field(.lastCalibrationCompleted, nil as Date?)
        sleepPending = field(.sleepPending, false)
        macOSLimitLiftedFrom = field(.macOSLimitLiftedFrom, nil as Int?)
        macOSLimitLiftedTo = field(.macOSLimitLiftedTo, nil as Int?)
        macOSLimitLiftedBefore = field(.macOSLimitLiftedBefore, nil as Int?)
        pausedAt = field(.pausedAt, nil as Int?)
        heatHoldAt = field(.heatHoldAt, nil as Int?)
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
        pausedAt = nil
    }

    public mutating func stopDischarge() { manualDischargeTarget = nil }

    public mutating func startTopUp() { topUpActive = true; manualDischargeTarget = nil; pausedAt = nil }
    public mutating func stopTopUp() { topUpActive = false }

    public mutating func startCalibration(now: Date, lowTarget: Int = 10) {
        manualDischargeTarget = nil
        topUpActive = false
        pausedAt = nil
        heatHoldAt = nil
        heat.phase = .idle
        calibration = CalibrationRun(startedAt: now, lowTarget: lowTarget)
    }

    public mutating func stopCalibration() { calibration = nil }

    /// While charging, macOS takes a new limit only when the battery's percentage next changes (SAFETY §2),
    /// so a pause is set this far above the charge: at the charge itself the battery would already be past
    /// it by then, and macOS would run the Mac on the battery to come back down.
    public static let pauseHeadroom = 1

    public enum PauseLevel: Equatable, Sendable {
        case at(Int)
        /// Under the lowest limit macOS takes.
        case tooLow
        /// At the limit, above it, or a percent under it: the limit stops the charge by itself.
        case limitStopsIt
    }

    /// Where a pause started now would stop the charge.
    public static func pauseLevel(percent: Int, charging: Bool, limit: Int) -> PauseLevel {
        if percent >= limit - pauseHeadroom { return .limitStopsIt }
        let at = charging ? percent + pauseHeadroom : percent
        return at < SystemChargeLimit.settableRange.lowerBound ? .tooLow : .at(at)
    }

    /// Takes over from a heat pause that holds the limit: resuming then starts heat protection afresh.
    public mutating func startPause(at level: Int) {
        pausedAt = level
        manualDischargeTarget = nil
        if heatHoldAt != nil {
            heatHoldAt = nil
            heat.phase = .idle
        }
    }
    public mutating func stopPause() { pausedAt = nil }

    /// Ends every pause that holds macOS's limit: it wasn't taken, was changed elsewhere, or Plateau is
    /// closing. A heat pause is followed by its charging window, as when it ends by itself; not when macOS
    /// never stopped the charge (`neverHeld`), since the battery has been charging all along.
    public mutating func endHolds(now: Date, neverHeld: Bool = false) {
        pausedAt = nil
        guard heatHoldAt != nil else { return }
        heatHoldAt = nil
        heat.phase = neverHeld ? .idle : .forcedCharging(until: now.addingTimeInterval(heat.window))
    }

    // MARK: Decision

    /// Where the limit can't be held, heat protection stops the charge by switching the charger off (the
    /// Mac runs from the battery): only on a real charge, never at `heatChargerFloor` or below (it ends
    /// `heatChargerFloorMargin` above it), and the guard below brings the charger back for sleep.
    ///
    /// - Parameter chargerHeldOff: true when Plateau has the charger switched off right now, as confirmed
    ///   by the helper (or the simulator), not merely requested. On some Macs (Mac16,7, seen 2026-12-17)
    ///   macOS then reports the charger as unplugged, which is indistinguishable from a real unplug. So
    ///   while the charger is held off, an "unplugged" reading is treated as "still plugged in": otherwise
    ///   a discharge would cancel itself on the next reading, or switch the charger off and on every tick.
    ///   The cost: a real unplug during a discharge isn't noticed; the discharge carries on from the
    ///   battery to its target (never below the floor), then the charger is switched back on.
    /// - Parameter macOSChargingToFull: macOS is charging past its own limit on purpose
    ///   (`MacOSFullChargeWatch`). Automatic discharge waits instead of undoing it, and the reason says so.
    /// - Parameter canHoldLimit: Plateau can set macOS's limit, so a heat pause holds it at the charge and
    ///   the Mac goes on running from the charger.
    /// - Parameter canSwitchCharger: the charger switch works here.
    public mutating func step(_ reading: BatterySnapshot, settings: ChargeSettings, now: Date,
                              chargerHeldOff: Bool = false, macOSChargingToFull: Bool = false,
                              canHoldLimit: Bool = false, canSwitchCharger: Bool = true) -> ControlOutput {
        var s = reading
        if chargerHeldOff && !s.isPluggedIn { s.isPluggedIn = true }
        var out = decide(s, settings: settings, now: now, macOSChargingToFull: macOSChargingToFull,
                         canHoldLimit: canHoldLimit, canSwitchCharger: canSwitchCharger)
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
                                 macOSChargingToFull: Bool, canHoldLimit: Bool, canSwitchCharger: Bool) -> ControlOutput {
        let heatOn = settings.heatProtectionEnabled
        // Set again below while the heat pause goes on.
        let heatHeld = heatHoldAt
        heatHoldAt = nil
        // 1. Calibration overrides everything else (heat protection is paused).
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

        // 2. Unplugged: Top up, manual discharge and a pause end.
        if !s.isPluggedIn {
            topUpActive = false
            manualDischargeTarget = nil
            pausedAt = nil
        }

        let limit = topUpActive ? 100 : settings.chargeLimit

        // Pause charging, until it's resumed. A limit moved down to it or under stops the charge by itself.
        if let at = pausedAt {
            if at < limit {
                return ControlOutput(allowCharging: false, adapterEnabled: true, mode: .pausedByUser,
                                     reason: "Paused until you resume, unplug or quit", limitHold: at)
            }
            pausedAt = nil
        }

        // A heat pause on the charger switch, and the charging window after it, hold the charger for their
        // few minutes: automatic discharge waits for them. Otherwise a pause during macOS's charge to full
        // (nothing charges while the charger is off) would read as the charge having stopped, and the
        // discharge would undo it.
        let heatHoldsCharger = heatOn && heat.isRunning(at: now)

        // 3. Discharge (manual, or automatic when above the limit).
        if s.isPluggedIn {
            if let target = manualDischargeTarget {
                if s.percent > target {
                    return dischargeOutput(target: target, manual: true)
                }
                manualDischargeTarget = nil
            }
            if settings.automaticDischarge && !topUpActive && !macOSChargingToFull && !heatHoldsCharger
                && s.percent > max(limit, Self.minimumDischargeTarget) {
                return dischargeOutput(target: limit, manual: false)
            }
        }

        // 4. Charge limit.
        var allow: Bool
        var mode: ControlMode
        var reason: String
        if limit >= 100 {
            allow = true
            if topUpActive {
                mode = s.isFull ? .full : .topUp
                reason = "Charging to 100% once, until you unplug"
            } else {
                mode = s.isFull ? .full : .charging
                reason = "The limit is 100%, so macOS manages charging"
            }
        } else if s.percent >= limit {
            allow = false
            mode = .holding
            reason = "At the \(limit)% limit, running from the charger"
        } else {
            allow = true
            mode = .charging
            reason = "Charging to \(limit)%"
        }

        // 5. Heat protection. A pause starts only on a real charge (under macOS's limit the battery can sit
        // not charging) and holds for its window. Holding macOS's limit, the Mac stays on the charger, so the
        // pause goes on for as long as the battery is hot. On the charger switch it starts from
        // `heatChargerStart` and the charger comes back for a window after each pause; that way also acts
        // above the limit, where macOS charges to full.
        // Off, the check still runs (while charging is allowed) so a pause ends and its charging window follows.
        let onCharger = heatHeld == nil && heat.isPaused(at: now)
        let way = heatWay(s, limit: limit, held: heatHeld, onCharger: onCharger, macOSChargingToFull: macOSChargingToFull,
                          canHoldLimit: canHoldLimit, canSwitchCharger: canSwitchCharger)
        var holding = false
        if case .hold = way { holding = true }
        // The pause that holds the limit now can be extended; any other that is over gets its charging window.
        let mayExtend = holding && heatHeld != nil
        if heatOn && !mayExtend { heat.endPauseIfOver(now: now) }
        let realCharge = s.isCharging || s.amperageMA >= Self.heatChargingMA
        let heatMayStart = !heatOn || heat.isPaused(at: now) || mayExtend
            || (realCharge && (holding || (way == .charger && s.percent >= Self.heatChargerStart)))
        if (allow || heatOn) && heatMayStart
            && heat.shouldPause(temperature: s.temperatureC, threshold: settings.maxTemperatureC,
                                enabled: settings.heatProtectionEnabled, now: now, extendWhileHot: holding) {
            // A pause holds for its window: by now the battery may have cooled, or its temperature not read.
            let threshold = Int(settings.maxTemperatureC)
            let why = s.temperatureC.flatMap { t -> String? in
                guard t > settings.maxTemperatureC else { return nil }
                // Within a rounding of the threshold, the reading would be shown as the threshold itself.
                if decimal(t) == decimal(settings.maxTemperatureC) { return "Battery is just above \(threshold) °C" }
                return "Battery at \(decimal(t)) °C is above \(threshold) °C"
            } ?? "Battery was above \(threshold) °C"
            if case .hold(let at) = way {
                heatHoldAt = at
                let hot = s.temperatureC.map { $0 > settings.maxTemperatureC } ?? false
                return ControlOutput(allowCharging: false, adapterEnabled: true, mode: .heatPaused,
                                     reason: "\(why): charging is paused " + (hot ? "until it cools" : "for at least \(Int(heat.window / 60)) minutes"),
                                     limitHold: at)
            }
            if way == .charger && s.isPluggedIn && s.percent > Self.heatChargerFloor + Self.heatChargerFloorMargin {
                // Heat wins over macOS charging past its limit, and over the limit's own words.
                return ControlOutput(allowCharging: false, adapterEnabled: false, preventSleep: false,
                                     mode: .heatPaused,
                                     reason: "\(why): running from the battery for \(Int(heat.window / 60)) minutes")
            }
            // Down to the floor's margin (or unplugged): the charger stays on for a window.
            heat.phase = .forcedCharging(until: now.addingTimeInterval(heat.window))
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

        return ControlOutput(allowCharging: allow, adapterEnabled: true, mode: mode, reason: reason)
    }

    /// How a heat pause can stop the charge right now.
    private enum HeatWay: Equatable {
        case hold(Int)      // macOS's Charge Limit, held at this percentage
        case charger        // the charger switch
        case none           // nothing can, or the limit is about to
    }

    private func heatWay(_ s: BatterySnapshot, limit: Int, held: Int?, onCharger: Bool, macOSChargingToFull: Bool,
                         canHoldLimit: Bool, canSwitchCharger: Bool) -> HeatWay {
        // Not for sleep: macOS would keep the held limit all night, with nothing awake to put it back.
        // Nor while macOS charges past its own limit: it isn't following it then.
        if sleepPending && held != nil { return .none }
        // A pause keeps the way it started with: with the charger off nothing charges, so macOS no longer
        // reads as charging past its limit, and the pause would end after a few seconds.
        if onCharger && canSwitchCharger { return .charger }
        // One that can't go on holding the limit ends; the charger switch isn't added on top of it.
        if held != nil && !canHoldLimit { return .none }
        if canHoldLimit && s.isPluggedIn && !sleepPending && !macOSChargingToFull {
            if let held, held < limit { return .hold(held) }
            switch Self.pauseLevel(percent: s.percent, charging: s.isCharging || s.amperageMA >= Self.heatChargingMA, limit: limit) {
            case .at(let level): return .hold(level)
            case .limitStopsIt: return .none
            case .tooLow: break
            }
        }
        return canSwitchCharger ? .charger : .none
    }

    private func dischargeOutput(target: Int, manual: Bool) -> ControlOutput {
        ControlOutput(allowCharging: false, adapterEnabled: false,
                      mode: .discharging,
                      reason: manual ? "Discharging to \(target)%" : "Automatic discharge to the \(target)% limit")
    }
}
