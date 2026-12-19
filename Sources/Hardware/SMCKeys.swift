import Foundation

/// The only SMC keys Plateau ever writes, and the exact values it writes.
/// Values are taken from community documentation of Apple-silicon firmware and are
/// selected by probing which keys exist; nothing outside this list is writable.
public enum SMCKeys {
    // Charge inhibit
    public static let chte = "CHTE"      // ui32: 01 00 00 00 = inhibit, 00 00 00 00 = allow
    public static let ch0b = "CH0B"      // ui8:  02 = inhibit, 00 = allow
    public static let ch0c = "CH0C"
    // Adapter disable (run from battery while plugged in)
    public static let chie = "CHIE"      // hex_: 08 = adapter off, 00 = adapter on
    public static let ch0i = "CH0I"      // ui8:  01 = adapter off, 00 = adapter on
    // MagSafe LED
    public static let aclc = "ACLC"      // ui8: 00 = system, 01 = off, 03 = green, 04 = orange (unverified)

    public static let temperatureCandidates = ["TB0T", "TB1T", "TB2T"]
    public static let systemPowerCandidates = ["PSTR"]
    public static let adapterPowerCandidates = ["PDTR"]

    public static var allProbed: [String] {
        [chte, ch0b, ch0c, chie, ch0i, aclc] + temperatureCandidates + systemPowerCandidates + adapterPowerCandidates
    }

    /// Bytes to write for a charge-inhibit state, sized to the key's actual length.
    public static func inhibitBytes(_ inhibit: Bool, method: ChargeInhibitMethod, size: Int) -> [UInt8] {
        switch method {
        case .chte:
            var b = [UInt8](repeating: 0, count: max(size, 1))
            b[0] = inhibit ? 1 : 0
            return b
        case .ch0bc:
            return [inhibit ? 0x02 : 0x00]
        }
    }

    public static func adapterBytes(enabled: Bool, method: AdapterControlMethod) -> [UInt8] {
        switch method {
        case .chie: return [enabled ? 0x00 : 0x08]
        case .ch0i: return [enabled ? 0x00 : 0x01]
        }
    }

    public static func ledByte(_ led: LEDState) -> UInt8 {
        switch led {
        case .system: return 0x00
        case .off: return 0x01
        case .green: return 0x03
        case .orange: return 0x04
        }
    }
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
    /// reason (both show as "absent" in `keyReport`; only the second is in `unreadable`). A lower-priority
    /// key is chosen only when every higher-priority one is definitely missing: one that failed to read
    /// may be the key this Mac uses, so the mechanism then stays unknown rather than wrong.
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
        if present[SMCKeys.chte] != nil {
            p.chargeInhibit = .chte
        } else if unreadable[SMCKeys.chte] == nil, present[SMCKeys.ch0b] != nil && present[SMCKeys.ch0c] != nil {
            p.chargeInhibit = .ch0bc
        }
        if present[SMCKeys.chie] != nil {
            p.adapterControl = .chie
        } else if unreadable[SMCKeys.chie] == nil, present[SMCKeys.ch0i] != nil {
            p.adapterControl = .ch0i
        }
        p.magsafeLED = present[SMCKeys.aclc] != nil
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
