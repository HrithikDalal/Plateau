import Foundation
import Testing

/// Architecture audit 3: features are named by an enum, not by their display title, so a renamed or
/// misspelled row is a compile error, and a row that isn't in the matrix can't be used.
@MainActor
@Suite("Feature identity")
struct FeatureIDTests {
    static let thisMac = HardwareProbe(smcAvailable: true, chargeInhibit: nil, adapterControl: .chie,
                                       temperatureKeys: ["TB0T"], systemPowerKey: "PSTR", adapterPowerKey: "PDTR", keyReport: [:])

    @Test func theMatrixHasEachFeatureExactlyOnce() {
        for probe in [Self.thisMac, AppModel.demoProbe] {
            for limit in [nil, 80] as [Int?] {
                let ids = FeatureMatrix.evaluate(probe: probe, helperConnected: true,
                                                 policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: limit).map(\.id)
                #expect(Set(ids) == Set(FeatureID.allCases), "every feature has a row")
                #expect(ids.count == FeatureID.allCases.count, "and only one")
            }
        }
    }

    /// The names shown on Hardware & Safety, and the ones links and saved navigation use, don't change.
    @Test func aRowsNameIsItsFeaturesRawValue() {
        let row = FeatureStatus(id: .chargeLimit, state: .works, detail: "")
        #expect(row.name == "Charge limit" && row.id == .chargeLimit)
        #expect(FeatureID.discharge.rawValue == "Discharge / automatic discharge")
        #expect(Set(FeatureID.allCases.map(\.rawValue)).count == FeatureID.allCases.count)
    }

    /// A row that is missing can't be used: before, an unknown name counted as usable.
    @Test func aFeatureWithNoRowCantBeUsed() {
        let rows = [FeatureStatus(id: .chargeLimit, state: .works, detail: ""),
                    FeatureStatus(id: .powerFlow, state: .approximate, detail: ""),
                    FeatureStatus(id: .topUp, state: .writeDisabled, detail: "")]
        #expect(AppModel.canUse(.chargeLimit, in: rows, realCapabilities: true))
        #expect(AppModel.canUse(.powerFlow, in: rows, realCapabilities: true))
        #expect(!AppModel.canUse(.topUp, in: rows, realCapabilities: true))
        #expect(!AppModel.canUse(.calibration, in: rows, realCapabilities: true), "no row: not usable")
        #expect(!AppModel.canUse(.calibration, in: [], realCapabilities: true))
    }

    /// The simulator pretends everything works, and says so in one place.
    @Test func theSimulatorCanUseEverything() {
        #expect(AppModel.canUse(.calibration, in: [], realCapabilities: false))
    }
}
