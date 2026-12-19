import Foundation
import Testing

@Suite("Maximum capacity: raw, filtered and what each means")
struct CapacityDetailTests {
    func snapshot(raw: Int?, filtered: Int?, design: Int?) -> BatterySnapshot {
        BatterySnapshot(percent: 74, hardwarePercent: 70.8, isPluggedIn: false, isCharging: false,
                        designCapacityMAh: design, fullChargeCapacityMAh: raw, filteredCapacityMAh: filtered)
    }
    let us = Locale(identifier: "en_US")

    @Test func bothPercentagesComeFromTheSameDesignCapacity() {
        // This Mac on 2026-12-19: raw 7,851, filtered 8,095, design 8,579 mAh.
        let s = snapshot(raw: 7_851, filtered: 8_095, design: 8_579)
        #expect(abs((s.healthPercent ?? 0) - 91.5) < 0.05)
        #expect(abs((s.filteredHealthPercent ?? 0) - 94.4) < 0.05)
    }

    @Test func theExplanationsCarryTheLiveNumbers() {
        let s = snapshot(raw: 7_851, filtered: 8_095, design: 8_579)
        #expect(s.rawCapacityExplanation(locale: us).contains(": 7,851 mAh, against 8,579 mAh when new."))
        #expect(s.filteredCapacityExplanation(locale: us).contains(": 8,095 mAh, against 8,579 mAh when new."))
        let later = snapshot(raw: 7_830, filtered: 8_090, design: 8_579)
        #expect(later.rawCapacityExplanation(locale: us).contains("7,830 mAh"), "a new reading, new numbers")
        #expect(later.filteredCapacityExplanation(locale: us).contains("8,090 mAh"))
    }

    @Test func aMissingNumberIsLeftOutNeverShownAsZero() {
        let noDesign = snapshot(raw: 7_851, filtered: 8_095, design: nil)
        #expect(noDesign.rawCapacityExplanation(locale: us).contains(": 7,851 mAh. It moves"))
        #expect(noDesign.filteredHealthPercent == nil && noDesign.healthPercent == nil)
        let noFiltered = snapshot(raw: 7_851, filtered: nil, design: 8_579)
        #expect(noFiltered.filteredCapacityExplanation(locale: us).hasPrefix("The same estimate, smoothed and adjusted to standard conditions. It moves far less"))
        #expect(noFiltered.filteredHealthPercent == nil)
        for text in [noDesign.rawCapacityExplanation(locale: us), noFiltered.filteredCapacityExplanation(locale: us),
                     snapshot(raw: 7_851, filtered: 8_095, design: 0).rawCapacityExplanation(locale: us)] {
            #expect(!text.contains(" 0 mAh"))
        }
    }

    @Test func historySavedBeforeTheFilteredFigureStillLoads() throws {
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot(raw: 7_851, filtered: 8_095, design: 8_579))) as! [String: Any]
        old.removeValue(forKey: "filteredCapacityMAh")
        let s = try JSONDecoder().decode(BatterySnapshot.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(s.fullChargeCapacityMAh == 7_851 && s.filteredCapacityMAh == nil)
    }
}
