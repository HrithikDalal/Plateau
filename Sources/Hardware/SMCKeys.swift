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

public enum HardwareProber {
    /// Read-only probe. Never writes. Works without root.
    public static func probe(smc: SMCAccess?) -> HardwareProbe {
        guard let smc else { return .none }
        var p = HardwareProbe(smcAvailable: true)
        var report: [String: String] = [:]
        var present: [String: SMC.KeyInfo] = [:]
        for key in SMCKeys.allProbed {
            if let info = try? smc.keyInfo(key) {
                present[key] = info
                report[key] = "\(info.type.trimmingCharacters(in: .whitespaces)) / \(info.size) B"
            } else {
                report[key] = "absent"
            }
        }
        if present[SMCKeys.chte] != nil {
            p.chargeInhibit = .chte
        } else if present[SMCKeys.ch0b] != nil && present[SMCKeys.ch0c] != nil {
            p.chargeInhibit = .ch0bc
        }
        if present[SMCKeys.chie] != nil {
            p.adapterControl = .chie
        } else if present[SMCKeys.ch0i] != nil {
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
        return p
    }
}
