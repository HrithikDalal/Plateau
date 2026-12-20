import Foundation
import Darwin

// com.plateau.helper — the only part of Plateau that can run as root.
//
// Read-only (no root, never writes):
//   com.plateau.helper --probe              which known SMC keys exist on this Mac
//   com.plateau.helper --status             probe + current values of the whitelisted keys
//   com.plateau.helper --list-keys [P...]   names/types of SMC keys with the given prefixes
//   com.plateau.helper --policy             show the write policy the daemon would load
//   com.plateau.helper --record             show the rollback record (what Plateau has changed)
//   com.plateau.helper --version            the source tree this binary was built from, and this Mac's stamp
//   com.plateau.helper --others             whether the other app is running (exit 0 none, 3 its app, 4 only a background process)
//
// Root:
//   sudo com.plateau.helper --reset         roll back every key Plateau changed (tracked on disk);
//                                           exit 0 done, 1 charger/charging left, 3 only macOS's limit/LED left,
//                                           4 charger key off with nothing recorded
//   sudo com.plateau.helper --verify-adapter --i-understand   supervised charger off/on test, 1–5 min (see docs/SAFETY.md)
//   sudo com.plateau.helper --verify-macos-limit --i-understand   supervised macOS Charge Limit test, 3–15 min;
//                                           exit 0 PASS, 2 inconclusive, 3 not restored (run --reset),
//                                           4 restored but not taken (System Settings), 5 restored, not yet confirmed
//   sudo com.plateau.helper --verify-led --i-understand       supervised LED test, needs your eyes
//   sudo com.plateau.helper --power-sample  read-only: one powermetrics run with the daemon's fixed
//                                           arguments, and what Plateau's parser reads from it
//   com.plateau.helper --daemon             (launchd only) serve the app over a Unix socket
//
// Safety rules:
//  * Only whitelisted keys (SMCKeys) are ever written, with fixed values.
//  * Every hardware write is OFF unless the root-owned policy file enables that mechanism.
//  * Before a non-default write, the mechanism is recorded as "dirty" on disk; rollback (start-up,
//    SIGTERM, --reset, app heartbeat loss) restores exactly those, even after a crash.
//  * Only root or admin-group members may talk to the daemon.

@main
struct HelperMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        switch args.first ?? "--help" {
        case "--probe":
            printJSON(HardwareProber.probe(smc: try? SMC()))
        case "--status":
            status()
        case "--list-keys":
            listKeys(prefixes: args.count > 1 ? Array(args.dropFirst()) : ["CH", "BC"])
        case "--read-keys":
            readKeys(Array(args.dropFirst()))
        case "--macos-limit":
            // Read-only: what `pmset -g battlimit` reports, as Plateau parses it.
            let l = SystemChargeLimitReader.read()
            let onCharger = BatteryReader(smc: nil, probe: .none).read()?.isPluggedIn
            print(l.summary(onCharger: onCharger))
            let none = onCharger == false ? "not reported on battery" : "none"
            print("limit in force: \(l.effectiveLimit.map { "\($0)%" } ?? none), reason is a manual charge limit: \(l.isManual ? "yes" : "no")")
        case "--policy":
            let (p, note) = PolicyLoader.load()
            print(note)
            printJSON(p)
        case "--version":
            print("Plateau helper, helper source \(BuildInfo.helperSource), protocol \(HelperIPC.protocolVersion)")
            print("this Mac: \(MachineIdentity.current.stamp)   (what a policy's \"verifiedOn\" entries must name)")
        case "--others":
            // Read-only: whether the other app is running (only process paths containing "otherapp" are looked at).
            let others = OtherBatteryApps.scan()
            print(others.summary ?? "No other-app process found.")
            exit(others.exitCode)
        case "--record":
            printRecord()
        case "--reset":
            requireRoot()
            // With the service running, ask it first: it resets on its own queue, so it can't be
            // between recording a change and making it. Then roll back here too (macOS's limit included).
            var lockFD: Int32?
            switch ServiceLock.attempt() {
            case .held(let fd): lockFD = fd   // kept until exit, so the service can't start mid-reset
            case .busy:
                print("The helper service is running: asking it to reset first (quit Plateau, or it will re-apply its state).")
                if let r = try? HelperClient.send(HelperRequest(command: .reset)) {
                    print(r.ok ? "Service reset: done." : "Service reset: \(r.error ?? "failed").")
                } else { print("Service reset: no answer; continuing here.") }
            case .unavailable: break
            }
            _ = lockFD
            do {
                let ctl = try SMCController.live()
                let restored = ctl.rollBack(why: "manual --reset", includingMacOSLimit: true, clearingGuesses: true)
                // The record on disk is the truth: anything still listed was not restored.
                let still = ctl.outstandingChanges
                let unrecorded = ctl.unrecordedChanges()
                for line in unrecorded { fputs("WARNING: \(line)\n", stderr) }
                let code = HelperExit.reset(outstanding: still, unrecorded: !unrecorded.isEmpty)
                if code != 0 {
                    if !restored.isEmpty { print("Restored: \(restored.joined(separator: ", ")).") }
                    if !still.isEmpty {
                        fputs("Reset incomplete: still recorded as changed: \(still.joined(separator: ", ")). See docs/SAFETY.md §5.\n", stderr)
                    }
                    exit(code)
                }
                print(restored.isEmpty ? "Nothing to roll back: Plateau has no outstanding hardware changes."
                                       : "Rolled back: \(restored.joined(separator: ", ")).")
            } catch {
                fputs("Reset failed: \(error)\n", stderr)
                exit(1)
            }
        case "--verify-adapter":
            requireRoot(); requireConsent(args, Consent.adapter)
            Verification.adapter()
        case "--verify-macos-limit":
            requireRoot(); requireConsent(args, Consent.macOSLimit)
            Verification.macOSLimit()
        case "--verify-led":
            requireRoot(); requireConsent(args, Consent.led)
            Verification.led()
        case "--power-sample":
            requireRoot()
            print("running: \(PowerMetrics.path) \(PowerMetrics.arguments.joined(separator: " "))")
            do {
                let data = try PowerMetrics.run()
                print("output: \(data.count) bytes")
                guard let s = PowerMetrics.parse(data) else { print("NOT UNDERSTOOD: no CPU, GPU or ANE power found"); exit(2) }
                func mW(_ v: Double?) -> String { v.map { String(format: "%.0f mW", $0) } ?? "not found" }
                print("cpu: \(mW(s.cpuMilliwatts))  gpu: \(mW(s.gpuMilliwatts))  ane: \(mW(s.aneMilliwatts))  combined: \(mW(s.combinedMilliwatts))")
            } catch {
                fputs("powermetrics failed: \(error)\n", stderr)
                exit(1)
            }
        case "--daemon":
            requireRoot()
            HelperDaemon().run()
        default:
            fputs("usage: com.plateau.helper [--probe | --status | --list-keys | --read-keys KEY… | --macos-limit | --policy | --record | --version | --others | --reset | --verify-adapter | --verify-macos-limit | --verify-led | --power-sample | --daemon]\n", stderr)
            exit(2)
        }
    }

    static func requireRoot() {
        if geteuid() != 0 {
            fputs("This command needs root (it can write SMC keys). Run it with sudo.\n", stderr)
            exit(77)
        }
    }

    enum Consent {
        static let adapter = "This switches the charger off for about 1 to 5 minutes by writing the SMC key CHIE, then back on."
        static let macOSLimit = "This raises macOS's own Charge Limit by 10 points through its preferences for up to about 9 minutes, waits for the battery to start charging, then puts the original values back. It doesn't touch the SMC."
        static let led = "This sets the MagSafe light through an unverified SMC key, three colours for 4 s each, then puts it back."
    }

    static func requireConsent(_ args: [String], _ what: String) {
        if !args.contains("--i-understand") {
            fputs("\(what) Read docs/SAFETY.md, then re-run with --i-understand.\n", stderr)
            exit(64)
        }
    }

    /// Read-only: what the rollback record lists. Needs no root (the record is readable by everyone)
    /// and takes no lock, so it works even while another Plateau process is busy.
    static func printRecord() {
        let store = HelperStateStore()
        print("record: \(store.path)")
        guard FileManager.default.fileExists(atPath: store.path) else {
            print("no record: Plateau has never changed anything here (or the record was removed)")
            if let ctl = try? SMCController.live() {
                for line in ctl.unrecordedChanges() { print("WARNING: \(line)") }
            }
            return
        }
        let r = store.read()
        if r.unreadable { print("UNREADABLE: treated as \"charger and charging may be changed\"; --reset restores those") }
        print("outstanding changes: \(r.state.dirty.isEmpty ? "none" : r.state.dirty.sorted().joined(separator: ", "))")
        if !r.state.assumed.isEmpty {
            print("listed only because an earlier record was unreadable (not known to be changed): \(r.state.assumed.sorted().joined(separator: ", "))")
        }
        if !r.trusted { print("not trusted (not root-owned, writable by others, or from a newer helper): recorded values won't be written back") }
        if let o = r.state.macOSLimitOriginal {
            print("macOS's Charge Limit before Plateau changed it: state \(o.featureState.map(String.init) ?? "absent"), limit \(o.limit.map(String.init) ?? "absent")")
        }
        if let w = r.state.macOSLimitWritten {
            print("macOS's Charge Limit as Plateau last set it: state \(w.featureState.map(String.init) ?? "absent"), limit \(w.limit.map(String.init) ?? "absent")")
        }
        if let led = r.state.ledOriginal { print("MagSafe light byte before Plateau changed it: \(String(format: "%02x", led))") }
        if let ctl = try? SMCController.live() {
            for line in ctl.unrecordedChanges() { print("WARNING: \(line)") }
        }
    }

    static func printJSON<T: Encodable>(_ value: T) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(value), let s = String(data: d, encoding: .utf8) { print(s) }
    }

    static func status() {
        guard let smc = try? SMC() else { print("SMC unavailable"); return }
        printJSON(HardwareProber.probe(smc: smc))
        for key in SMCKeys.allProbed {
            guard let r = try? smc.read(key) else { continue }
            let hex = r.bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
            print("\(key) [\(r.info.type)] = \(hex)")
        }
    }

    /// Read-only: prints the current bytes of the named keys (at most 16, four-character names,
    /// at most 16 bytes each shown). Needs no root and never writes.
    static func readKeys(_ keys: [String]) {
        guard !keys.isEmpty, keys.count <= 16, keys.allSatisfy({ $0.utf8.count == 4 }) else {
            fputs("usage: --read-keys KEY [KEY ...]   (1-16 four-character SMC keys; read-only)\n", stderr); exit(1)
        }
        guard let smc = try? SMC() else { print("SMC unavailable"); exit(1) }
        for k in keys {
            guard let r = try? smc.read(k) else { print("\(k)  absent"); continue }
            let shown = r.bytes.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " ")
            print("\(k)  \(r.info.type) / \(r.info.size) B = \(shown)\(r.bytes.count > 16 ? " …" : "")")
        }
    }

    static func listKeys(prefixes: [String]) {
        guard let smc = try? SMC() else { print("SMC unavailable"); exit(1) }
        let n = smc.keyCount()
        print("total keys: \(n)")
        for i in 0..<n {
            guard let k = smc.key(at: i), prefixes.contains(where: { k.hasPrefix($0) }) else { continue }
            let info = try? smc.keyInfo(k)
            print("\(k)  \(info?.type ?? "?") / \(info?.size ?? 0) B")
        }
    }
}
