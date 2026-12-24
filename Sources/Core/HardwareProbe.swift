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

    /// The probe the app goes by while connected: the helper's finding for the charger switch, which it
    /// writes as root, and the app's own readings (temperature, power), since a key root can read may not
    /// be readable by the app. The key report adds the helper's entries.
    ///
    /// Where the helper found nothing, the app's finding stays: the helper looks again only when a write
    /// needs the key, so hiding the feature would mean nothing ever asks. The helper still refuses a write
    /// it can't make.
    public func preferringControls(of helper: HardwareProbe?) -> HardwareProbe {
        guard let helper, helper.smcAvailable else { return self }
        var p = self
        p.smcAvailable = true
        p.adapterControl = helper.adapterControl ?? adapterControl
        p.keyReport.merge(helper.keyReport) { mine, theirs in theirs == "absent" ? mine : theirs }
        return p
    }
}
