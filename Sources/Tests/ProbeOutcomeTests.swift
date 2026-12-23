import Foundation
import Testing

/// A key that fails to read for a reason other than "missing" may be the key this Mac uses. The probe
/// keeps the two apart: an unreadable charger key leaves the charger unknown, not missing.
@Suite("Probe: missing versus unreadable keys")
struct ProbeOutcomeTests {
    @Test func aMissingKeyIsAbsentAndAnUnreadableOneIsNot() {
        let smc = FakeSMC.thisMac()
        smc.unreadableKeys = ["TB1T"]
        let o = HardwareProber.examine(smc: smc)
        #expect(o.unreadable["TB1T"] != nil)
        #expect(!o.isAbsent("TB1T"))
        #expect(o.isAbsent("TB2T"))
        #expect(o.probe.keyReport["TB1T"] == "absent")   // the report still reads the same as before
        #expect(o.probe.adapterControl == .chie)
    }

    /// The older charger key (CH0I) is never used, and an unreadable CHIE leaves the charger unknown.
    @Test func onlyAReadableCHIEIsTheCharger() {
        let older = FakeSMC(keys: ["CH0I": ("ui8 ", [0])])
        #expect(HardwareProber.examine(smc: older).probe.adapterControl == nil)
        let smc = FakeSMC.thisMac()
        smc.unreadableKeys = ["CHIE"]
        let o = HardwareProber.examine(smc: smc)
        #expect(o.probe.adapterControl == nil && o.unreadable["CHIE"] != nil && !o.isAbsent("CHIE"))
    }

    @Test func probeStillReturnsTheSameProbe() {
        let smc = FakeSMC.thisMac()
        smc.unreadableKeys = ["TB1T"]
        #expect(HardwareProber.probe(smc: smc) == HardwareProber.examine(smc: smc).probe)
        #expect(HardwareProber.examine(smc: nil).probe == .none)
    }
}
