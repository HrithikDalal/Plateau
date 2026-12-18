import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt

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
        let controller: SMCController?
        do { controller = try SMCController.live() } catch {
            log("SMC unavailable: \(error)")
            controller = nil
        }
        // Held for the daemon's lifetime, so a supervised --verify-* check can't run beside it.
        serviceLock = ServiceLock.tryHold()
        if serviceLock == nil { log("couldn't take \(ServiceLock.path): a supervised check may be running") }
        service = HelperService(controller: controller, now: MonotonicClock.now(),
                                setLowPowerMode: Self.runPmset, log: { [weak self] in self?.log($0) })
        queue.sync { service.start() }
        installSignalHandlers()
        registerForSleep()
        startWatchdog()

        let service = self.service!
        let queue = self.queue
        let server = HelperSocketServer(path: HelperIPC.socketPath, authorize: { PeerAuth.isAuthorized($0) },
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
        guard req.command == .setLowPowerMode else {
            return queue.sync { service.process(req, from: uid, now: MonotonicClock.now()) }
        }
        switch queue.sync(execute: { service.lowPowerModeGate(req, uid: uid, now: MonotonicClock.now()) }) {
        case .refuse(let why):
            return queue.sync { service.lowPowerModeReply(.failure(HelperError.unsupported(why))) }
        case .run(let on):
            let outcome = Result { try runPmset(on) }
            return queue.sync { service.lowPowerModeReply(outcome) }
        }
    }

    static func runPmset(_ on: Bool) throws -> Int32 {
        try TimedProcess.run("/usr/bin/pmset", ["-a", "lowpowermode", on ? "1" : "0"], timeout: pmsetTimeout)
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            src.setEventHandler { [weak self] in
                self?.service.terminate(why: "signal \(sig)")
                unlink(HelperIPC.socketPath)
                exit(0)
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
    private func registerForSleep() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(ctx, &powerPort, { refcon, _, messageType, argument in
            guard let refcon else { return }
            let daemon = Unmanaged<HelperDaemon>.fromOpaque(refcon).takeUnretainedValue()
            daemon.handlePower(messageType: messageType, argument: argument)
        }, &powerNotifier)
        if let powerPort { IONotificationPortSetDispatchQueue(powerPort, queue) }
        if rootPort == 0 { log("could not register for sleep notifications") }
    }

    /// Runs on `queue` (the notification port is attached to it), so it is serialised with requests.
    private func handlePower(messageType: UInt32, argument: UnsafeMutableRawPointer?) {
        // kIOMessageSystemWillSleep = 0xE0000280, kIOMessageCanSystemSleep = 0xE0000270
        switch messageType {
        case 0xE000_0280, 0xE000_0270:
            service.willSleep()
            IOAllowPowerChange(rootPort, Int(bitPattern: argument))
        default:
            break
        }
    }
}
