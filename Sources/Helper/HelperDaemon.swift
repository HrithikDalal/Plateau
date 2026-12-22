import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt

/// Carries the service's completion to a background run and back. Sendable by hand: it is only ever
/// called on the daemon's state queue, after the hop back.
private struct QueueHandoff: @unchecked Sendable {
    let call: (Result<Data, Error>) -> Void
    init(_ call: @escaping (Result<Data, Error>) -> Void) { self.call = call }
}

/// Hands a setup check's work to its own thread.
private struct SetupWork: @unchecked Sendable {
    let run: () -> Void
}

/// The root daemon's shell: signals, the 15 s watchdog timer, sleep notifications and the socket.
/// Every decision is made by `HelperService`, which the tests drive directly; this file only wires
/// it to the system (and is the part that only the owner's supervised install can exercise).
final class HelperDaemon {
    private let queue = DispatchQueue(label: "com.plateau.helper.state")
    private var service: HelperService!
    private var server: HelperSocketServer!
    private var signalSources: [DispatchSourceSignal] = []
    private var watchdog: DispatchSourceTimer?
    private var serviceLock: Int32?
    static let pmsetTimeout = HelperDaemonLimits.pmsetTimeout

    func run() {
        // A reply to an app that already gave up must fail with EPIPE, not kill the daemon
        // before its rollback handler runs.
        signal(SIGPIPE, SIG_IGN)
        // Held for the daemon's lifetime, so a supervised --verify-* check can't run beside it. If a
        // check holds it, don't start at all: start-up's rollback would switch the charger mid-check.
        // launchd starts the daemon again about 10 s later (KeepAlive). A lock file that can't be
        // opened at all doesn't stop the start-up rollback.
        switch ServiceLock.attempt() {
        case .held(let fd): serviceLock = fd
        case .busy:
            log("\(ServiceLock.path) is held (a supervised check is running): not starting; launchd will retry")
            exit(1)
        case .unavailable(let why):
            log("couldn't open \(ServiceLock.path) (\(why)): starting without it")
        }
        // Without the SMC nothing can be rolled back: keep trying (a change may be outstanding) rather
        // than serve requests that would all fail.
        var controller: SMCController?
        var tries = 0
        while controller == nil {
            do { controller = try SMCController.live() } catch {
                if tries % 20 == 0 { log("SMC unavailable (\(error)): retrying every 30 s") }
                tries += 1
                Thread.sleep(forTimeInterval: 30)
            }
        }
        service = HelperService(controller: controller, now: MonotonicClock.now(),
                                setLowPowerMode: Self.runPmset, log: { [weak self] in self?.log($0) },
                                pause: { Thread.sleep(forTimeInterval: $0) },
                                runPowerMetrics: { [queue] done in
                                    // Off the state queue (a sample takes about a second); back on it to store.
                                    let handBack = QueueHandoff(done)
                                    DispatchQueue.global(qos: .utility).async {
                                        let result = Result { try PowerMetrics.run() }
                                        queue.async { handBack.call(result) }
                                    }
                                },
                                setEnergyMode: Self.runPmsetEnergyMode,
                                setup: Self.makeSetupRunner(),
                                readLimit: { SystemChargeLimitReader.read() })
        queue.sync { service.start() }
        installSignalHandlers()
        let sleepGuard = registerForSleep()
        queue.sync { service.sleepGuardAvailable = sleepGuard }
        startWatchdog()

        let service = self.service!
        let queue = self.queue
        let server = HelperSocketServer(path: HelperIPC.socketPath, mode: 0o660, group: HelperIPC.adminGroup,
                                        authorize: { PeerAuth.isAuthorized($0) },
                                        handle: { req, uid in Self.handle(req, uid: uid, service: service, queue: queue) })
        do { try server.bind() } catch { log("\(error)"); exit(1) }
        self.server = server
        let listener = Thread { server.serve() }
        listener.start()
        dispatchMain()
    }

    private func log(_ s: String) { fputs("[plateau-helper] \(s)\n", stderr) }

    /// Every request is decided on `queue`. A Low Power Mode change is checked there, but `pmset` runs
    /// off it, so the watchdog, battery floor, sleep handling and SIGTERM rollback never wait for it.
    private static func handle(_ req: HelperRequest, uid: uid_t?, service: HelperService, queue: DispatchQueue) -> HelperResponse {
        if req.command == .setEnergyMode {
            switch queue.sync(execute: { service.energyModeGate(req, uid: uid, now: MonotonicClock.now()) }) {
            case .refuse(let why):
                return queue.sync { service.lowPowerModeReply(.failure(HelperError.unsupported(why))) }
            case .run(let mode, let scope):
                let outcome = Result { try runPmsetEnergyMode(mode, scope) }
                return queue.sync { service.energyModeReply(mode, scope, outcome) }
            }
        }
        guard req.command == .setLowPowerMode else {
            return queue.sync { service.process(req, from: uid, now: MonotonicClock.now()) }
        }
        switch queue.sync(execute: { service.lowPowerModeGate(req, uid: uid, now: MonotonicClock.now()) }) {
        case .refuse(let why):
            return queue.sync { service.lowPowerModeReply(.failure(HelperError.unsupported(why))) }
        case .run(let on, let scope):
            let outcome = Result { try runPmset(on, scope) }
            return queue.sync { service.lowPowerModeReply(outcome) }
        }
    }

    // MARK: Setup checks

    /// The five setup checks, each run on its own thread with its own controller (its own SMC
    /// connection, the same rollback record on disk), as the supervised CLI checks run in their own
    /// process. The Mac is kept from idle sleep while one runs; a forced sleep stops it (HelperService).
    private static func makeSetupRunner() -> SetupCheckRunner {
        func awake<T>(_ why: String, _ body: () -> T) -> T {
            let release = Verification.holdAwake("Plateau setup check: \(why)")
            defer { release() }
            return body()
        }
        let sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
        let checks: [SetupFeature: SetupCheck] = [
            .adapterControl: { stop, log in
                guard let ctl = try? SMCController.live() else { return .failed("The SMC couldn't be opened for the check.") }
                let reader = BatteryReader(smc: ctl.smc, probe: ctl.probe)
                let env = AdapterVerification.Environment(
                    smc: ctl.smc, controller: ctl, read: { reader.read() }, wait: sleep, stop: stop, log: log,
                    inputPower: { ctl.probe.adapterPowerKey.flatMap { ctl.smc.readNumber($0) } })
                return awake("charger") { SetupCheckOutcome(AdapterVerification(env: env).run()) }
            },
            .macOSChargeLimit: { stop, log in
                guard let ctl = try? SMCController.live() else { return .failed("The SMC couldn't be opened for the check.") }
                let reader = BatteryReader(smc: ctl.smc, probe: ctl.probe)
                let env = MacOSLimitVerification.Environment(
                    controller: ctl, readLimit: { SystemChargeLimitReader.read() }, wait: sleep, stop: stop, log: log,
                    readCHLT: { (try? ctl.smc.read("CHLT")).map { hex($0.bytes) } },
                    readBattery: { reader.read() },
                    allowNoLimit: SetupFeature.noLimitFormApproved)
                return awake("macOS charge limit") { SetupCheckOutcome(MacOSLimitVerification(env: env).run()) }
            },
            .powerMode: { stop, log in
                if let why = stop.reason { return .stopped(why) }
                let check = PowerModeVerification(
                    read: {
                        guard case .success(let text) = PmsetReport.run(["-g"], timeout: pmsetTimeout) else { return nil }
                        return EnergyModeReading.parse(text)
                    },
                    set: Self.runPmsetEnergyMode)
                let (passed, detail) = check.run()
                log(detail)
                return passed ? .passed(evidence: "Energy Mode \(detail), \(ISO8601DateFormatter().string(from: Date()))") : .failed(detail)
            },
            .powerMetrics: { stop, log in
                if let why = stop.reason { return .stopped(why) }
                do {
                    let sample = PowerMetrics.parse(try PowerMetrics.run())
                    log("powermetrics: CPU \(sample?.cpuMilliwatts.map { "\(Int($0)) mW" } ?? "none"), GPU \(sample?.gpuMilliwatts.map { "\(Int($0)) mW" } ?? "none")")
                    guard let sample, PowerSampleCheck.passed(sample) else { return .failed("powermetrics gave no CPU and GPU power reading") }
                    return .passed(evidence: "powermetrics sample with CPU and GPU power, \(ISO8601DateFormatter().string(from: Date()))")
                } catch {
                    return .failed("powermetrics failed: \(error)")
                }
            },
            .magsafeLED: { stop, log in
                guard let ctl = try? SMCController.live() else { return .failed("The SMC couldn't be opened for the check.") }
                let ok = awake("MagSafe light") { LEDSequence.run(ctl: ctl, stop: stop, wait: sleep, log: log) }
                if ok { return .passed(evidence: "green, orange and off written and read back; original restored") }
                return stop.reason.map { .stopped($0) } ?? .failed("Not every colour was written and read back; see the lines above.")
            },
        ]
        return SetupCheckRunner(store: SetupStore(), checks: checks, stamp: MachineIdentity.current.stamp,
                                helperSource: BuildInfo.helperShort, clock: Date.init,
                                start: { work in
                                    let job = SetupWork(run: work)
                                    Thread.detachNewThread { job.run() }
                                })
    }

    static func runPmset(_ on: Bool, _ scope: PowerSourceScope) throws -> Int32 {
        try TimedProcess.run("/usr/bin/pmset", PowerSourceScope.pmsetArguments(lowPowerMode: on, scope: scope), timeout: pmsetTimeout)
    }

    /// `pmset -b|-c powermode 0|1|2`: fixed arguments, one source, the same time limit.
    static func runPmsetEnergyMode(_ mode: EnergyMode, _ scope: PowerSourceScope) throws -> Int32 {
        try TimedProcess.run("/usr/bin/pmset", PowerSourceScope.pmsetArguments(energyMode: mode, scope: scope), timeout: pmsetTimeout)
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            src.setEventHandler { [weak self] in
                // Retried for about 5 s; a non-zero status marks a rollback that didn't finish (the
                // log says what's left, and the next start-up or --reset retries it).
                let clean = self?.service.terminate(why: "signal \(sig)") ?? true
                unlink(HelperIPC.socketPath)
                exit(clean ? 0 : 3)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    private func startWatchdog() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 15, repeating: 15)
        t.setEventHandler { [weak self] in self?.service.watchdogTick(now: MonotonicClock.now()) }
        t.resume()
        watchdog = t
    }

    // MARK: System sleep

    private var powerPort: IONotificationPortRef?
    private var powerNotifier: io_object_t = 0
    private var rootPort: io_connect_t = 0

    /// Before the Mac sleeps, re-enable the adapter (nothing can supervise a discharge while asleep).
    /// Returns false if the registration failed; the service then refuses to switch the charger off.
    private func registerForSleep() -> Bool {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(ctx, &powerPort, { refcon, _, messageType, argument in
            guard let refcon else { return }
            let daemon = Unmanaged<HelperDaemon>.fromOpaque(refcon).takeUnretainedValue()
            daemon.handlePower(messageType: messageType, argument: argument)
        }, &powerNotifier)
        guard rootPort != 0, let powerPort else {
            log("could not register for sleep notifications: switching the charger off is refused")
            return false
        }
        IONotificationPortSetDispatchQueue(powerPort, queue)
        return true
    }

    /// Runs on `queue` (the notification port is attached to it), so it is serialised with requests.
    private func handlePower(messageType: UInt32, argument: UnsafeMutableRawPointer?) {
        // kIOMessageCanSystemSleep = 0xE0000270, kIOMessageSystemWillSleep = 0xE0000280,
        // kIOMessageSystemHasPoweredOn = 0xE0000300
        switch messageType {
        case 0xE000_0270:
            // Idle sleep asks first: refuse it while the charger can't be confirmed on. Not latched: another
            // process may still refuse this sleep, and then no powered-on message follows.
            if service.willSleep() { IOAllowPowerChange(rootPort, Int(bitPattern: argument)) }
            else { IOCancelPowerChange(rootPort, Int(bitPattern: argument)) }
        case 0xE000_0280:
            // Sleep that is going ahead (lid closed, menu, or idle sleep allowed): latch, so a request
            // queued behind this can't switch the charger off again, try, then let it go.
            service.systemWillSleep(now: MonotonicClock.now())
            IOAllowPowerChange(rootPort, Int(bitPattern: argument))
        case 0xE000_0300:
            service.systemHasPoweredOn()
        default:
            break
        }
    }
}
