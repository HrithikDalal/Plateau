import Foundation

/// Which SMC mechanism (if any) lets the Mac run from battery while plugged in. Probed, never assumed.
public enum AdapterControlMethod: String, Codable, Sendable {
    case chie = "CHIE"          // 0x08 = adapter off
}

/// Result of a read-only hardware probe (no root needed). Pure data so it can be
/// produced by the app, the helper, or a test fixture.
public struct HardwareProbe: Codable, Equatable, Sendable {
    public var smcAvailable: Bool
    public var adapterControl: AdapterControlMethod?
    public var temperatureKeys: [String]
    public var systemPowerKey: String?
    public var adapterPowerKey: String?
    /// key -> "type/size" or "absent", for the Hardware page.
    public var keyReport: [String: String]

    public init(smcAvailable: Bool = false,
                adapterControl: AdapterControlMethod? = nil,
                temperatureKeys: [String] = [], systemPowerKey: String? = nil,
                adapterPowerKey: String? = nil, keyReport: [String: String] = [:]) {
        self.smcAvailable = smcAvailable
        self.adapterControl = adapterControl
        self.temperatureKeys = temperatureKeys
        self.systemPowerKey = systemPowerKey
        self.adapterPowerKey = adapterPowerKey
        self.keyReport = keyReport
    }

    public static let none = HardwareProbe()

    /// Architect 8: the probe the app goes by while the helper is connected. The helper runs as root and
    /// is what writes, so what it found for the mechanism it controls (the charger) wins: it can read keys the app can't. The readings the app takes itself (temperature,
    /// power) stay this probe's: a key root can read may not be readable by the app. The key report adds
    /// the helper's entries.
    ///
    /// Where the helper found nothing, the app's own finding stays. The helper probes once at start and
    /// again only when a write needs a key it hasn't found (E5), so a key it couldn't read at start stays
    /// missing from its replies until something asks for it. Dropping the app's finding there would hide
    /// the feature, so nothing would ever ask. The helper still decides: it refuses a write it can't make.
    public func preferringControls(of helper: HardwareProbe?) -> HardwareProbe {
        guard let helper, helper.smcAvailable else { return self }
        var p = self
        p.smcAvailable = true
        p.adapterControl = helper.adapterControl ?? adapterControl
        p.keyReport.merge(helper.keyReport) { mine, theirs in theirs == "absent" ? mine : theirs }
        return p
    }
}
