import Foundation
import Testing

/// A key that fails to read for a reason other than "missing" may be the key this Mac uses. The probe
/// keeps the two apart and never falls back past an unreadable key to a lower-priority one.
@Suite("Probe: missing versus unreadable keys")
struct ProbeOutcomeTests {
    @Test func aMissingKeyIsAbsentAndAnUnreadableOneIsNot() {
        let smc = FakeSMC.thisMac()
        smc.unreadableKeys = ["CHTE"]
        let o = HardwareProber.examine(smc: smc)
        #expect(o.unreadable["CHTE"] != nil)
        #expect(!o.isAbsent("CHTE"))
        #expect(o.isAbsent("CH0B"))
        #expect(o.probe.keyReport["CHTE"] == "absent")   // the report still reads the same as before
        #expect(o.probe.adapterControl == .chie)
    }

    @Test func noFallbackToCH0BCPastAnUnreadableCHTE() {
        let smc = FakeSMC(keys: ["CH0B": ("hex_", [0]), "CH0C": ("hex_", [0])])
        #expect(HardwareProber.examine(smc: smc).probe.chargeInhibit == .ch0bc)   // CHTE missing: fall back
        smc.unreadableKeys = ["CHTE"]
        #expect(HardwareProber.examine(smc: smc).probe.chargeInhibit == nil)      // CHTE unreadable: unknown
    }

    @Test func noFallbackToCH0IPastAnUnreadableCHIE() {
        let smc = FakeSMC(keys: ["CH0I": ("ui8 ", [0])])
        #expect(HardwareProber.examine(smc: smc).probe.adapterControl == .ch0i)
        smc.unreadableKeys = ["CHIE"]
        #expect(HardwareProber.examine(smc: smc).probe.adapterControl == nil)
    }

    @Test func probeStillReturnsTheSameProbe() {
        let smc = FakeSMC.thisMac()
        smc.unreadableKeys = ["CHTE"]
        #expect(HardwareProber.probe(smc: smc) == HardwareProber.examine(smc: smc).probe)
        #expect(HardwareProber.examine(smc: nil).probe == .none)
    }
}
