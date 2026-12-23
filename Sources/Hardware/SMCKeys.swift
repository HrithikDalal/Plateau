import Foundation

/// The only SMC keys Plateau ever writes, and the exact values it writes.
/// Values are taken from community documentation of Apple-silicon firmware and are
/// selected by probing which keys exist; nothing outside this list is writable.
public enum SMCKeys {
    // Adapter disable (run from battery while plugged in)
    public static let chie = "CHIE"      // hex_: 08 = adapter off, 00 = adapter on

    public static let temperatureCandidates = ["TB0T", "TB1T", "TB2T"]
    public static let systemPowerCandidates = ["PSTR"]
    public static let adapterPowerCandidates = ["PDTR"]

    /// Every key Plateau may write. `SMC.write` refuses any other, whatever its caller asks.
    public static let writable: Set<String> = [chie]

    public static func checkWritable(_ key: String) throws {
        guard writable.contains(key) else { throw SMC.SMCError.notWritable(key) }
    }

    public static var allProbed: [String] {
        [chie] + temperatureCandidates + systemPowerCandidates + adapterPowerCandidates
    }

    public static func adapterBytes(enabled: Bool) -> [UInt8] { [enabled ? 0x00 : 0x08] }
}

/// A probe, plus which keys couldn't be read for a reason other than "missing".
public struct ProbeOutcome: Sendable {
    public var probe: HardwareProbe
    /// Keys whose read failed with an error other than "key not found": key -> error.
    public var unreadable: [String: String]

    /// True only if the SMC itself said the key is missing.
    public func isAbsent(_ key: String) -> Bool {
        probe.keyReport[key] == "absent" && unreadable[key] == nil
    }
}

public enum HardwareProber {
    /// Read-only probe. Never writes. Works without root.
    public static func probe(smc: SMCAccess?) -> HardwareProbe {
        examine(smc: smc).probe
    }

    /// The probe, keeping apart a key the SMC says is missing and one whose read failed for another
    /// reason (both show as "absent" in `keyReport`; only the second is in `unreadable`). A charger key
    /// that failed to read leaves the mechanism unknown, and the helper looks again when a write needs it.
    public static func examine(smc: SMCAccess?) -> ProbeOutcome {
        guard let smc else { return ProbeOutcome(probe: .none, unreadable: [:]) }
        var p = HardwareProbe(smcAvailable: true)
        var report: [String: String] = [:]
        var present: [String: SMC.KeyInfo] = [:]
        var unreadable: [String: String] = [:]
        for key in SMCKeys.allProbed {
            do {
                let info = try smc.keyInfo(key)
                present[key] = info
                report[key] = "\(info.type.trimmingCharacters(in: .whitespaces)) / \(info.size) B"
            } catch SMC.SMCError.keyNotFound {
                report[key] = "absent"
            } catch {
                report[key] = "absent"
                unreadable[key] = "\(error)"
            }
        }
        if present[SMCKeys.chie] != nil { p.adapterControl = .chie }
        p.temperatureKeys = SMCKeys.temperatureCandidates.filter { key in
            guard present[key] != nil, let v = smc.readNumber(key) else { return false }
            return v > 0 && v < 90   // plausible battery temperature in °C
        }
        p.systemPowerKey = SMCKeys.systemPowerCandidates.first { present[$0] != nil && smc.readNumber($0) != nil }
        p.adapterPowerKey = SMCKeys.adapterPowerCandidates.first { present[$0] != nil && smc.readNumber($0) != nil }
        p.keyReport = report
        return ProbeOutcome(probe: p, unreadable: unreadable)
    }
}
