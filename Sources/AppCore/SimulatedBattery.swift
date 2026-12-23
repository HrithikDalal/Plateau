import Foundation

/// A simple physical model of a laptop battery, used for tests and the app's Simulation mode.
/// It reacts to `ControlOutput` the way real hardware would, so whole scenarios can be
/// run without touching the SMC.
public struct SimulatedBattery: Codable, Equatable, Sendable {
    public var charge: Double            // 0–100 %
    public var pluggedIn: Bool
    public var temperatureC: Double
    public var ambientC: Double = 28
    public var capacityWh: Double = 70
    public var systemLoadW: Double = 9
    public var chargeRateW: Double = 45
    public var adapterW: Double = 67
    public var cycles: Int = 191
    public var healthPercent: Double = 92
    public var lowPowerMode = false
    /// Like Mac16,7 (seen 2026-12-17): while the charger is switched off, macOS reports it as unplugged.
    public var reportsUnpluggedWhileChargerOff = true

    private(set) public var lastOutput: ControlOutput = .passthrough

    public init(charge: Double, pluggedIn: Bool, temperatureC: Double = 30) {
        self.charge = charge
        self.pluggedIn = pluggedIn
        self.temperatureC = temperatureC
    }

    public var isChargingNow: Bool { pluggedIn && lastOutput.adapterEnabled && lastOutput.allowCharging && charge < 100 }
    public var drawingFromBattery: Bool { !pluggedIn || !lastOutput.adapterEnabled }
    /// The charger is connected but switched off by the last output.
    public var chargerHeldOff: Bool { !lastOutput.adapterEnabled }
    /// What macOS would report as "plugged in".
    public var reportedPluggedIn: Bool { pluggedIn && !(reportsUnpluggedWhileChargerOff && chargerHeldOff) }

    public mutating func apply(_ output: ControlOutput) { lastOutput = output }

    /// Watts into (+) or out of (−) the battery. On the charger the Mac's own draw comes first, so a
    /// charger rated below it leaves the battery to make up the difference, even while "charging".
    /// Charging tapers above 80% like real lithium-ion charging. `held` is what the battery does when
    /// the charger covers everything and charging is paused.
    func batteryPowerW(held: Double) -> Double {
        if drawingFromBattery { return -systemLoadW }
        let spare = adapterW - systemLoadW
        if isChargingNow {
            let taper = charge < 80 ? 1.0 : max(0.08, (100 - charge) / 20)
            return min(chargeRateW * taper, spare)
        }
        return spare < 0 ? spare : held
    }

    /// The charger is rated below what the Mac draws, so the battery is losing charge on it.
    public var chargerTooWeak: Bool { pluggedIn && !drawingFromBattery && adapterW < systemLoadW }

    /// Advances time.
    public mutating func advance(seconds: TimeInterval) {
        let hours = seconds / 3600
        let batteryW = batteryPowerW(held: -0.02)   // tiny self-discharge while held on the adapter
        charge = min(100, max(0, charge + batteryW / capacityWh * 100 * hours))
        // Temperature drifts toward a target that depends on charge power.
        let target = ambientC + max(0, batteryW) * 0.22 + (drawingFromBattery ? 2 : 0)
        let k = min(1, seconds / 600)
        temperatureC += (target - temperatureC) * k
    }

    public func snapshot(at date: Date) -> BatterySnapshot {
        let designMAh = 6075
        let fullMAh = Int(Double(designMAh) * healthPercent / 100)
        let voltage = 11_400 + Int(charge * 17)
        let batteryW = batteryPowerW(held: 0)
        let charging = isChargingNow && batteryW > 0
        let amps = Int(batteryW / (Double(voltage) / 1000) * 1000)
        let pct = Int(charge.rounded(.down))
        return BatterySnapshot(
            timestamp: date, percent: pct, hardwarePercent: max(0, charge - 2.5),
            isPluggedIn: reportedPluggedIn, isCharging: charging, fullyCharged: charge >= 100,
            voltageMV: voltage, amperageMA: amps, temperatureC: temperatureC, cycleCount: cycles,
            designCapacityMAh: designMAh, fullChargeCapacityMAh: fullMAh,
            adapterRatedWatts: reportedPluggedIn ? adapterW : nil,
            systemPowerW: systemLoadW,   // the Mac's own draw, excluding battery charging
            adapterInputW: pluggedIn && lastOutput.adapterEnabled ? min(adapterW, systemLoadW + max(0, batteryW)) : 0,
            minutesToEmpty: drawingFromBattery && !reportedPluggedIn ? Int(charge / 100 * capacityWh / systemLoadW * 60) : nil,
            minutesToFull: charging ? Int((100 - charge) / 100 * capacityWh / max(1, batteryW) * 60) : nil,
            lowPowerMode: lowPowerMode,
            filteredCapacityMAh: min(designMAh, fullMAh + designMAh * 3 / 100))   // the raw figure reads a little low, as on real Macs
    }
}
