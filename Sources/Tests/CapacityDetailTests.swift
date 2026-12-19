import Foundation
import Testing

@Suite("Maximum capacity: what the percentage is made of")
struct CapacityDetailTests {
    func snapshot(full: Int?, design: Int?) -> BatterySnapshot {
        BatterySnapshot(percent: 74, hardwarePercent: 70.8, isPluggedIn: false, isCharging: false,
                        designCapacityMAh: design, fullChargeCapacityMAh: full)
    }
    let us = Locale(identifier: "en_US")

    @Test func showsFullAgainstDesignWithThousandsSeparators() {
        let s = snapshot(full: 4_598, design: 5_003)
        #expect(s.capacityDetail(locale: us) == "4,598 of 5,003 mAh")
        #expect(abs((s.healthPercent ?? 0) - 91.9) < 0.05, "the same two numbers make the percentage")
    }

    @Test func nothingWhenEitherIsMissing() {
        #expect(snapshot(full: 4_598, design: nil).capacityDetail(locale: us) == nil, "never 'of 0 mAh'")
        #expect(snapshot(full: nil, design: 5_003).capacityDetail(locale: us) == nil)
        #expect(snapshot(full: 4_598, design: 0).capacityDetail(locale: us) == nil)
    }

    @Test func isntTheGaugesChargeLevel() {
        let s = snapshot(full: 4_598, design: 5_003)
        #expect(!(s.capacityDetail(locale: us) ?? "").contains("70.8"))
    }
}
