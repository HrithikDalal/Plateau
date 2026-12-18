import Foundation
import Darwin

// com.plateau.helper — the only part of Plateau that can run as root.
//
// Read-only (no root, never writes):
//   com.plateau.helper --probe              which known SMC keys exist on this Mac
//   com.plateau.helper --status             probe + current values of the whitelisted keys
//   com.plateau.helper --list-keys [P...]   names/types of SMC keys with the given prefixes
//   com.plateau.helper --policy             show the write policy the daemon would load
//
// Root:
//   sudo com.plateau.helper --reset         roll back every key Plateau changed (tracked on disk)
//   sudo com.plateau.helper --verify-adapter --i-understand   supervised charger off/on test, 1–5 min (see docs/SAFETY.md)
//   sudo com.plateau.helper --verify-led --i-understand       supervised LED test, needs your eyes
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
            print(l.summary)
            print("limit in force: \(l.effectiveLimit.map { "\($0)%" } ?? "none"), reason is a manual charge limit: \(l.isManual ? "yes" : "no")")
        case "--policy":
            let (p, note) = PolicyLoader.load()
            print(note)
            printJSON(p)
        case "--reset":
            requireRoot()
            do {
                let ctl = try SMCController.live()
                let restored = ctl.rollBack(why: "manual --reset", includingMacOSLimit: true)
                // The record on disk is the truth: anything still listed was not restored.
                if ctl.hasOutstandingChanges {
                    fputs("Reset incomplete: the rollback record still lists changes. Nothing was removed; see docs/SAFETY.md §4.\n", stderr)
                    exit(1)
                }
                print(restored.isEmpty ? "Nothing to roll back: Plateau has no outstanding hardware changes."
                                       : "Rolled back: \(restored.joined(separator: ", ")).")
            } catch {
                fputs("Reset failed: \(error)\n", stderr)
                exit(1)
            }
        case "--verify-adapter":
            requireRoot(); requireConsent(args)
            Verification.adapter()
        case "--verify-macos-limit":
            requireRoot(); requireConsent(args)
            Verification.macOSLimit()
        case "--verify-led":
            requireRoot(); requireConsent(args)
            Verification.led()
        case "--daemon":
            requireRoot()
            HelperDaemon().run()
        default:
            fputs("usage: com.plateau.helper [--probe | --status | --list-keys | --read-keys KEY… | --macos-limit | --policy | --reset | --verify-adapter | --verify-macos-limit | --verify-led | --daemon]\n", stderr)
            exit(2)
        }
    }

    static func requireRoot() {
        if geteuid() != 0 {
            fputs("This command needs root (it can write SMC keys). Run it with sudo.\n", stderr)
            exit(77)
        }
    }

    static func requireConsent(_ args: [String]) {
        if !args.contains("--i-understand") {
            fputs("This switches the charger off for about 1 to 2.5 minutes by writing an unverified SMC key. Read docs/SAFETY.md, then re-run with --i-understand.\n", stderr)
            exit(64)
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
