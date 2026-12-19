import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt

/// Root-only wiring for the supervised tests: binary trust, signals, sleep and the log file.
/// The test logic itself is in AdapterVerification.swift so it can run against a fake SMC.
enum Verification {
    static let logPath = (WritePolicy.statePath as NSString).deletingLastPathComponent + "/verify-adapter.log"

    /// Refuses to run unless this binary can't be swapped by a non-root user (see docs/SAFETY.md §4).
    private static func requireTrustedBinary() {
        let raw = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let path = (raw as NSString).resolvingSymlinksInPath
        let (ok, why) = FileTrust.isTrustedExecutable(path)
        guard ok else {
            fputs("""
            Refusing to run as root from a location a normal user can change: \(why).
            Copy this build to a new root-owned folder first, and use that copy for --reset too
            (docs/SAFETY.md §4; the folder name is up to you, docs/HANDOFF-NEXT.md says which to use):
              sudo install -d -o root -g wheel -m 755 /var/tmp/plateau-verify-N
              sudo install -o root -g wheel -m 755 build/com.plateau.helper /var/tmp/plateau-verify-N/

            """, stderr)
            exit(1)
        }
    }

    /// Refuses to run beside the helper service or the other app: either could change the same thing in the
    /// middle of the check. Returns the service lock, held until the process exits.
    private static func requireExclusive() -> Int32 {
        guard let fd = ServiceLock.tryHold() else {
            fputs("""
            Refusing to run: the helper service (or another supervised check) is running and could change
            the same thing during the check. Stop it first:  sudo launchctl bootout system/\(HelperIPC.label)

            """, stderr)
            exit(1)
        }
        let others = OtherBatteryApps.scan()
        if others.otherAppRunning {
            fputs("Refusing to run: \(others.summary!)\n", stderr)
            exit(1)
        }
        if let note = others.summary { fputs("Note: \(note) Consider removing it (the other app's own uninstaller) before relying on a result.\n", stderr) }
        return fd
    }

    /// Signals only set the stop flag (via dispatch, outside signal context); the test loop restores.
    private static func installStopSources(_ stop: StopRequest) -> [DispatchSourceSignal] {
        signal(SIGPIPE, SIG_IGN)
        return [SIGINT, SIGTERM, SIGHUP].map { sig in
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            src.setEventHandler { stop.request("signal \(sig)") }
            src.resume()
            return src
        }
    }

    /// Prevents idle sleep for the test. Returns a release function.
    private static func holdAwake(_ why: String = "Plateau charger-off verification") -> () -> Void {
        var id: IOPMAssertionID = 0
        let ok = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             why as CFString, &id) == kIOReturnSuccess
        return { if ok { IOPMAssertionRelease(id) } }
    }

    /// Forced sleep (lid closed, Apple menu → Sleep): stop the test and hold the sleep until the
    /// charger is back on, up to 10 s. Idle sleep is refused while the test runs.
    private final class SleepGuard: @unchecked Sendable {
        let stop: StopRequest
        let restored = DispatchSemaphore(value: 0)
        var port: io_connect_t = 0
        var notifier: io_object_t = 0
        init(stop: StopRequest) { self.stop = stop }

        /// kIOMessageCanSystemSleep and kIOMessageSystemWillSleep (C macros Swift doesn't import).
        static let canSleep: UInt32 = 0xE000_0270
        static let willSleep: UInt32 = 0xE000_0280
        private let queue = DispatchQueue(label: "plateau.verify.sleep")

        func start() {
            var notifyPort: IONotificationPortRef?
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            port = IORegisterForSystemPower(refcon, &notifyPort, { refcon, _, message, arg in
                guard let refcon else { return }
                let me = Unmanaged<SleepGuard>.fromOpaque(refcon).takeUnretainedValue()
                let token = Int(bitPattern: arg)
                switch message {
                case SleepGuard.canSleep:
                    IOCancelPowerChange(me.port, token)          // refuse idle sleep during the test
                case SleepGuard.willSleep:
                    me.stop.request("system going to sleep")      // forced sleep: restore first
                    _ = me.restored.wait(timeout: .now() + 10)
                    IOAllowPowerChange(me.port, token)
                default: break
                }
            }, &notifier)
            if let notifyPort { IONotificationPortSetDispatchQueue(notifyPort, queue) }
            if port == 0 { fputs("warning: couldn't register for sleep notifications; keep the lid open\n", stderr) }
        }
    }

    static func adapter() {
        requireTrustedBinary()
        let held = requireExclusive()
        defer { ServiceLock.release(held) }
        guard let ctl = try? SMCController.live() else { fputs("SMC unavailable\n", stderr); exit(1) }
        let stop = StopRequest()
        let sources = installStopSources(stop)
        let release = holdAwake()
        let sleepGuard = SleepGuard(stop: stop)
        sleepGuard.start()
        // The state folder may not exist yet (the first live run found no log for this reason): create it
        // first, root-owned like the rollback record, and say so plainly if the log still can't be opened.
        let logDir = (logPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o755])
        let logFile = fopen(logPath, "a")
        if logFile == nil {
            fputs("warning: couldn't open \(logPath) (\(String(cString: strerror(errno)))). This terminal output is the only record; save it.\n", stderr)
        }
        let reader = BatteryReader(smc: ctl.smc, probe: ctl.probe)
        let env = AdapterVerification.Environment(
            smc: ctl.smc, controller: ctl, read: { reader.read() },
            wait: { usleep(UInt32($0 * 1_000_000)) }, stop: stop,
            log: { line in
                print(line); fflush(stdout)
                if let logFile { fputs(line + "\n", logFile); fflush(logFile) }
            },
            onRestoreAttempted: { sleepGuard.restored.signal() },
            inputPower: { ctl.probe.adapterPowerKey.flatMap { ctl.smc.readNumber($0) } })
        env.log("[\(ISO8601DateFormatter().string(from: Date()))] verify-adapter, \(MachineIdentity.current.stamp), helper source \(BuildInfo.helperShort)")
        if let note = OtherBatteryApps.scan().summary { env.log("note: \(note)") }
        let report = AdapterVerification(env: env).run()
        sleepGuard.restored.signal()
        release()
        _ = sources

        env.log("")
        switch report.outcome {
        case .pass:
            env.log("Result: PASS. With the charger off the battery drained, and it stopped draining once restored.")
            env.log("This proves only the charger on/off control. It says nothing about pausing charging (limit, sailing).")
            env.log("To enable discharge features, add to \(WritePolicy.path) (root-owned, mode 644):")
            env.log("  \"adapterControl\": true,")
            env.log("  \"evidence\": {\"adapterControl\": \"CHIE verified \(ISO8601DateFormatter().string(from: Date()))\"},")
            env.log("  \"verifiedOn\": {\"adapterControl\": \"\(MachineIdentity.current.stamp)\"}")
            env.log("(A macOS update turns it off again until this check passes on the new build.)")
        case .refused(let why): env.log("Not run: \(why)")
        case .inconclusive(let why):
            env.log("Result: INCONCLUSIVE (\(why)). Leave adapterControl off.")
            env.log("This means the test couldn't confirm the switch, not that it doesn't work.")
        case .interrupted(let why): env.log("Stopped early (\(why)). The charger was switched back on and confirmed.")
        case .restoreFailed: env.log("Result: RESTORE FAILED. See above.")
        }
        env.log(logFile != nil ? "Log: \(logPath)" : "No log file was written; this terminal output is the only record.")
        if let logFile { fclose(logFile) }
        exit(report.exitCode)
    }

    /// One supervised check that setting macOS's Charge Limit through its preferences works here.
    static func macOSLimit() {
        requireTrustedBinary()
        let held = requireExclusive()
        defer { ServiceLock.release(held) }
        guard let ctl = try? SMCController.live() else { fputs("SMC unavailable\n", stderr); exit(1) }
        let stop = StopRequest()
        let sources = installStopSources(stop)
        // Idle sleep is refused during the check; a forced sleep stops it and waits (up to 10 s) for the
        // preferences to be restored.
        let release = holdAwake("Plateau macOS charge-limit verification")
        let sleepGuard = SleepGuard(stop: stop)
        sleepGuard.start()
        let reader = BatteryReader(smc: ctl.smc, probe: ctl.probe)
        let path = (logPath as NSString).deletingLastPathComponent + "/verify-macos-limit.log"
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let logFile = fopen(path, "a")
        if logFile == nil { fputs("warning: couldn't open \(path); this terminal output is the only record; save it.\n", stderr) }
        let env = MacOSLimitVerification.Environment(
            controller: ctl, readLimit: { SystemChargeLimitReader.read() },
            wait: { usleep(UInt32($0 * 1_000_000)) }, stop: stop,
            log: { line in
                print(line); fflush(stdout)
                if let logFile { fputs(line + "\n", logFile); fflush(logFile) }
            },
            readCHLT: { (try? ctl.smc.read("CHLT")).map { hex($0.bytes) } },
            readBattery: { reader.read() },
            onRestored: { sleepGuard.restored.signal() })
        env.log("[\(ISO8601DateFormatter().string(from: Date()))] verify-macos-limit, \(MachineIdentity.current.stamp), helper source \(BuildInfo.helperShort)")
        if let note = OtherBatteryApps.scan().summary { env.log("note: \(note)") }
        let report = MacOSLimitVerification(env: env).run()
        sleepGuard.restored.signal()
        release()
        _ = sources
        env.log("")
        switch report.outcome {
        case .pass:
            env.log("Result: PASS. macOS took the raised limit from the preferences and the battery started charging;")
            env.log("with the original values restored, macOS reported the original limit and the charging stopped.")
            env.log("This proves that Plateau can set macOS's limit and that macOS charges by it. Writing 100% (Top up,")
            env.log("calibration) and how far below the limit macOS resumes charging are not covered.")
            env.log("To let Plateau set it, add to \(WritePolicy.path) (root-owned, mode 644):")
            env.log("  \"macOSChargeLimit\": true,")
            env.log("  \"evidence\": {\"macOSChargeLimit\": \"MCL preferences and charging response verified \(ISO8601DateFormatter().string(from: Date()))\"},")
            env.log("  \"verifiedOn\": {\"macOSChargeLimit\": \"\(MachineIdentity.current.stamp)\"}")
            env.log("(A macOS update turns it off again until this check passes on the new build.)")
        case .refused(let why): env.log("Not run: \(why)")
        case .inconclusive(let why):
            env.log("Result: INCONCLUSIVE (\(why)). Leave macOSChargeLimit off. The original values were restored.")
            env.log("This means the check couldn't confirm it, not that it doesn't work.")
        case .interrupted(let why): env.log("Stopped early (\(why)). The original values were restored; check --macos-limit.")
        case .restoreFailed(let why):
            env.log("Result: RESTORE FAILED (\(why)). The preferences weren't put back: run --reset, then check System Settings → Battery.")
        case .restoreNotApplied(let why):
            env.log("Result: RESTORE NOT TAKEN (\(why)). The preferences hold the original, but macOS didn't take it.")
            env.log("Set the limit in System Settings → Battery. --reset won't help. Leave macOSChargeLimit off.")
        case .restoreUnconfirmed(let why):
            env.log("Result: RESTORE NOT YET CONFIRMED (\(why)). The preferences hold the original; macOS should take it")
            env.log("at the battery's next percent change. Check --macos-limit later; if it hasn't, set it in System Settings → Battery.")
            env.log("Leave macOSChargeLimit off.")
        }
        env.log(logFile != nil ? "Log: \(path)" : "No log file was written; this terminal output is the only record.")
        if let logFile { fclose(logFile) }
        exit(report.exitCode)
    }

    static func led() {
        requireTrustedBinary()
        let held = requireExclusive()
        defer { ServiceLock.release(held) }
        guard let ctl = try? SMCController.live() else { fputs("SMC unavailable\n", stderr); exit(1) }
        guard ctl.probe.magsafeLED else { print("No MagSafe LED key found."); exit(0) }
        let stop = StopRequest()
        let sources = installStopSources(stop)
        print("Watch the MagSafe connector. Each colour is shown for 4 s, then the original value is restored.")
        defer {
            ctl.rollBack(why: "LED verification finished")
            let now = (try? ctl.smc.read(SMCKeys.aclc).bytes).map(hex) ?? "unreadable"
            print("ACLC now reads \(now); recorded original \(ctl.recordedLEDOriginal.map { hex([$0]) } ?? "none").")
            _ = sources
        }
        colours: for (name, led) in [("green", LEDState.green), ("orange", .orange), ("off", .off)] {
            print("  requesting \(name) (byte 0x\(String(SMCKeys.ledByte(led), radix: 16)))")
            do {
                try ctl.recordLEDOriginalIfNeeded()
                try ctl.recordForVerification("led")
                try ctl.smc.write(SMCKeys.aclc, bytes: [SMCKeys.ledByte(led)])
            } catch {
                print("  aborted: \(error)")
                return
            }
            for _ in 0..<16 {
                if stop.reason != nil { print("  stopped early"); break colours }
                usleep(250_000)
            }
        }
        print("Record what you saw for each value. Enable \"magsafeLED\" in the policy only if all three matched.")
    }
}
