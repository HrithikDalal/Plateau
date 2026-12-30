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
        // The controller's own lines go through the same writer, so they count towards the size check.
        controller?.logSink = { [helperLog] in helperLog.line($0) }
        let batteryReader = controller.map { BatteryReader(smc: $0.smc, probe: $0.probe) }
        service = HelperService(controller: controller, now: MonotonicClock.now(),
                                log: { [weak self] in self?.log($0) },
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
                                setup: Self.makeSetupRunner(log: helperLog),
                                readLimit: { SystemChargeLimitReader.read() },
                                readBattery: { batteryReader?.read() },
                                inputPower: { controller.flatMap { c in c.probe.adapterPowerKey.flatMap { c.smc.readNumber($0) } } })
        queue.sync { self.service.start() }
        installSignalHandlers()
        let sleepGuard = registerForSleep()
        queue.sync { self.service.sleepGuardAvailable = sleepGuard }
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

    /// One writer for every line the daemon logs, from whichever queue (`HelperLog`).
    private let helperLog = HelperLog()
    private func log(_ s: String) { helperLog.line(s) }

    /// Every request is decided on `queue`, by the route the tests drive too (`HelperService.handle`).
    private static func handle(_ req: HelperRequest, uid: uid_t?, service: HelperService, queue: DispatchQueue) -> HelperResponse {
        service.handle(req, from: uid, now: { MonotonicClock.now() }, onQueue: { work in queue.sync(execute: work) })
    }

    // MARK: Setup checks

    /// The four setup checks, each run on its own thread with its own controller (its own SMC
    /// connection, the same rollback record on disk), as the supervised CLI checks run in their own
    /// process. The Mac is kept from idle sleep while one runs; a forced sleep stops it (HelperService).
    /// Each check's controller logs through the daemon's one writer, as the daemon's own does: a line
    /// written beside it straight to stderr could be lost to a trim.
    private static func makeSetupRunner(log helperLog: HelperLog) -> SetupCheckRunner {
        func awake<T>(_ why: String, _ body: () -> T) -> T {
            let release = Verification.holdAwake("Plateau setup check: \(why)")
            defer { release() }
            return body()
        }
        let sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
        let checks: [SetupFeature: SetupCheck] = [
            .adapterControl: { stop, log in
                guard let ctl = try? SMCController.live() else { return .failed("The SMC couldn't be opened for the check.") }
                ctl.logSink = { helperLog.line($0) }
                let reader = BatteryReader(smc: ctl.smc, probe: ctl.probe)
                let env = AdapterVerification.Environment(
                    smc: ctl.smc, controller: ctl, read: { reader.read() }, wait: sleep, stop: stop, log: log,
                    inputPower: { ctl.probe.adapterPowerKey.flatMap { ctl.smc.readNumber($0) } })
                return awake("charger") { SetupCheckOutcome(AdapterVerification(env: env).run()) }
            },
            .macOSChargeLimit: { stop, log in
                guard let ctl = try? SMCController.live() else { return .failed("The SMC couldn't be opened for the check.") }
                ctl.logSink = { helperLog.line($0) }
                let reader = BatteryReader(smc: ctl.smc, probe: ctl.probe)
                let env = MacOSLimitVerification.Environment(
                    controller: ctl, readLimit: { SystemChargeLimitReader.read() }, wait: sleep, stop: stop, log: log,
                    readCHLT: { (try? ctl.smc.read("CHLT")).map { hex($0.bytes) } },
                    readBattery: { reader.read() },
                    inputPower: { ctl.probe.adapterPowerKey.flatMap { ctl.smc.readNumber($0) } },
                    allowNoLimit: SetupFeature.noLimitFormApproved)
                return awake("macOS charge limit") { SetupCheckOutcome(MacOSLimitVerification(env: env).run()) }
            },
            .powerMode: SetupChecks.energyMode(read: {
                                                   let reading = PowerModeVerification.readLive(timeout: pmsetTimeout)
                                                   Self.energyModeWriter.learn(from: reading)
                                                   return reading
                                               },
                                               set: Self.runPmsetEnergyMode),
            .powerMetrics: SetupChecks.powerSample(sample: { PowerMetrics.parse(try PowerMetrics.run()) }),
        ]
        return SetupCheckRunner(store: SetupStore(), checks: checks, stamp: MachineIdentity.current.stamp,
                                helperSource: BuildInfo.helperShort, clock: Date.init,
                                start: { work in
                                    let job = SetupWork(run: work)
                                    Thread.detachNewThread { job.run() }
                                })
    }

    private static let energyModeWriter = EnergyModeWriter(
        read: { EnergyModeReader.read(timeout: EnergyModeWriter.lookUpTimeout) },
        run: { try TimedProcess.run("/usr/bin/pmset", $0, timeout: pmsetTimeout) })

    /// `pmset -b|-c powermode 0|1|2`, or `lowpowermode 0|1` on a Mac without it: fixed arguments, one
    /// source, the same time limit.
    static func runPmsetEnergyMode(_ mode: EnergyMode, _ scope: PowerSourceScope) throws -> Int32 {
        try energyModeWriter.set(mode, scope)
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
