import Foundation
import Testing

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

final class BatteryLevel { var percent: Int? = 80 }

func tempDir() -> String {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-it-\(UUID().uuidString)").path
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}

func makeController(_ smc: FakeSMC, policy: WritePolicy, level: BatteryLevel, dir: String,
                            macOSLimit: MacOSLimitAccess? = nil) -> SMCController {
    SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: policy, policyNote: "test",
                  store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false),
                  batteryPercent: { level.percent }, macOSLimit: macOSLimit)
}

/// A Mac in memory: fake SMC, the helper's real decision code, a clock, and a battery that reports
/// "unplugged" while CHIE holds the charger off.
@MainActor
final class FakeMac {
    let smc = FakeSMC.thisMac()
    let level = BatteryLevel()
    var cablePluggedIn = true
    /// Whether the battery reports charging (only while the charger is connected and on).
    var charging = false
    /// Battery current: negative while the battery helps power the Mac.
    var amperageMA = 0
    /// macOS's time to 100% while plugged in.
    var minutesToFull: Int? = nil
    var temperatureC: Double? = nil
    /// The charger's rating and the Mac's draw, for the weak-charger rule (nil: not reported).
    var adapterWatts: Double? = nil
    /// How long a reply takes to reach the app (0: at once). The helper acts when the request arrives; the
    /// app hears `replyDelay` later. Past the real client's 2 s socket timeout the app gets a timeout error
    /// instead, though the helper has already acted.
    var replyDelay: TimeInterval = 0
    static let clientTimeout = TimeInterval(HelperClient.defaultTimeout)
    /// Replies on their way, in the order sent (the real client's queue is serial).
    private var inTransit: [(due: Date, deliver: () -> Void)] = []
    /// Replies the app has received.
    private(set) var delivered = 0
    var systemPowerW: Double? = nil
    /// What the charger delivers (SMC), read only while it's connected and switched on.
    var adapterInputW: Double? = nil
    /// Some Macs keep saying "plugged in" with the charger switched off (Mac16,7 doesn't).
    var reportsPluggedWhileChargerOff = false
    var now = t0
    var installed = true
    /// While true, every send fails as if the helper weren't answering.
    var helperDown = false
    /// A helper of another protocol version: it carries out only a reset (as the real one does, through
    /// `IncomingRequest`), and every reply reads as a version mismatch.
    var helperProtocol: Int?
    /// While true, the battery can't be read.
    var batteryUnreadable = false
    var sent: [HelperRequest.Command] = []
    /// Low Power Mode per source: Energy Mode's Low Power, as macOS keeps it.
    var lowPower: [PowerSourceScope: Bool] {
        get { [.battery: energyMode[.battery] == .low, .charger: energyMode[.charger] == .low] }
        set { for (scope, on) in newValue where on != (energyMode[scope] == .low) { energyMode[scope] = on ? .low : .automatic } }
    }
    /// Each Low Power Mode change made through the helper, in order: Energy Mode set to Low Power, or
    /// from Low Power back to Automatic.
    var pmsetCalls: [LowPowerChange] = []
    var watchdogActions: [HelperService.WatchdogAction] = []
    /// What the fake helper answers to the five setup requests (nil: a helper without setup checks).
    var setupStatus: SetupStatus?
    /// Every setup request the app sent, in order.
    var setupRequests: [HelperRequest] = []
    let service: HelperService
    private var lastWatchdog = t0

    /// What the fake powermetrics prints (protocol 3), and how many times it ran.
    var powerMetricsOutput: Result<Data, Error> = .failure(HelperError.unsupported("no powermetrics in this test"))
    var powerMetricsRuns = 0
    /// Energy Mode per source as the fake pmset keeps it, and each change made (protocol 3).
    var energyMode: [PowerSourceScope: EnergyMode] = [.battery: .automatic, .charger: .high]
    var energyModeCalls: [EnergyModeChange] = []
    /// The fake pmset's exit status for powermode (0: done; anything else: failed, nothing changed).
    var energyModeExitStatus: Int32 = 0

    /// `unreadableAtStart`: SMC keys that can't be read while the helper starts (and probes).
    init(policy: WritePolicy = WritePolicy(adapterControl: true), macOSLimit: MacOSLimitAccess? = nil,
         unreadableAtStart: Set<String> = []) {
        smc.unreadableKeys = unreadableAtStart
        let power = PowerBox()
        let energy = EnergyBox()
        service = HelperService(controller: makeController(smc, policy: policy, level: level, dir: tempDir(), macOSLimit: macOSLimit),
                                now: t0, runPowerMetrics: { done in power.run?(done) },
                                setEnergyMode: { mode, scope in energy.run?(mode, scope) ?? 1 })
        energy.run = { [unowned self] mode, scope in
            guard policy.powerMode else { Issue.record("pmset powermode must not run"); return 1 }
            energyModeCalls.append(EnergyModeChange(mode, scope))
            guard energyModeExitStatus == 0 else { return energyModeExitStatus }
            if mode == .low || (mode == .automatic && energyMode[scope] == .low) { pmsetCalls.append(LowPowerChange(mode == .low, scope)) }
            energyMode[scope] = mode
            return 0
        }
        power.run = { [unowned self] done in
            guard policy.powerMetrics else { Issue.record("powermetrics must not run"); return }
            powerMetricsRuns += 1
            done(powerMetricsOutput)
        }
        (macOSLimit as? FakeMacOSLimit)?.onCharger = { [unowned self] in cablePluggedIn && !chargerOff }
    }

    var chargerOff: Bool { smc.keys["CHIE"]!.bytes != [0x00] }

    var hooks: AppHooks {
        AppHooks(probe: HardwareProber.probe(smc: smc),
                 readBattery: { [unowned self] at in
                     batteryUnreadable ? nil : BatterySnapshot(timestamp: at, percent: level.percent ?? 0,
                                     isPluggedIn: cablePluggedIn && !chargerOff, isCharging: charging && cablePluggedIn && !chargerOff,
                                     amperageMA: amperageMA, temperatureC: temperatureC,
                                     adapterRatedWatts: cablePluggedIn && (!chargerOff || reportsPluggedWhileChargerOff) ? adapterWatts : nil,
                                     systemPowerW: systemPowerW, adapterInputW: cablePluggedIn && !chargerOff ? adapterInputW : nil,
                                     minutesToFull: minutesToFull,
                                     lowPowerMode: lowPower[cablePluggedIn && !chargerOff ? .charger : .battery] ?? false) },
                 helperInstalled: { [unowned self] in installed },
                 sendToHelper: { [unowned self] req, done in
                     sent.append(req.command)
                     if helperDown { done(.failure(HelperClient.ClientError.connectFailed(ECONNREFUSED))); return }
                     if let other = helperProtocol {
                         if req.command == .reset { _ = service.process(HelperRequest(command: .reset), now: now) }
                         done(.failure(HelperClient.ClientError.incompatible(other))); return
                     }
                     var reply: HelperResponse
                     switch req.command {
                     case .runCheck, .stopCheck, .checkStatus, .switchOff:
                         setupRequests.append(req)
                         reply = HelperResponse(ok: setupStatus != nil, error: setupStatus == nil ? HelperService.setupUnavailable : nil)
                         reply.setup = setupStatus
                     default:
                         reply = service.process(req, now: now)
                     }
                     guard replyDelay > 0 else { delivered += 1; done(.success(reply)); return }
                     let late = replyDelay > Self.clientTimeout
                     inTransit.append((due: now + min(replyDelay, Self.clientTimeout), deliver: { [unowned self] in
                         delivered += 1
                         done(late ? .failure(HelperClient.ClientError.io("timed out")) : .success(reply))
                     }))
                 },
                 now: { [unowned self] in now })
    }

    /// The app on this Mac, started, then `seconds` of ticks. `limit`: what `pmset -g battlimit` reports;
    /// `change`: anything else a test needs of the hooks.
    func launch(limit: FakeMacOSLimit? = nil, running seconds: TimeInterval = 0,
                change: (inout AppHooks) -> Void = { _ in }) -> AppModel {
        var hooks = hooks
        if let limit { hooks.readSystemLimit = { limit.limitReading } }
        change(&hooks)
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        if seconds > 0 { run(seconds, model: model) }
        return model
    }

    /// Advances the clock, running the daemon's 15 s watchdog on schedule and the app's tick.
    func run(_ seconds: TimeInterval, every step: TimeInterval = 5, model: AppModel, check: (() -> Void)? = nil) {
        let end = now + seconds
        while now < end {
            now += step
            while now.timeIntervalSince(lastWatchdog) >= 15 {
                lastWatchdog += 15
                watchdogActions += service.watchdogTick(now: lastWatchdog)
            }
            deliverDueReplies()
            model.tick()
            check?()
        }
    }
}

extension FakeMac {
    /// Hands the app every reply whose time has come, oldest first.
    func deliverDueReplies() {
        while let first = inTransit.first, first.due <= now {
            inTransit.removeFirst()
            first.deliver()
        }
    }
    var repliesInTransit: Int { inTransit.count }
}

/// Lets the fake's pmset runner refer to the fake, which owns the service it is handed to.
final class EnergyBox { var run: ((EnergyMode, PowerSourceScope) -> Int32)? }
final class PowerBox { var run: ((@escaping (Result<Data, Error>) -> Void) -> Void)? }
