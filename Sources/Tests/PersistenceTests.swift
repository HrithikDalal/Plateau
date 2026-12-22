import Foundation
import Testing

/// Saved settings must survive version changes and never load out of range.
@Suite("Saved settings")
struct PersistenceTests {
    private func decode(_ json: String) throws -> ChargeSettings {
        try JSONDecoder().decode(ChargeSettings.self, from: Data(json.utf8))
    }

    @Test func roundTripsUnchanged() throws {
        var s = ChargeSettings()
        s.chargeLimit = 75; s.sailingEnabled = true; s.sailingRange = 7; s.heatProtectionEnabled = true
        s.maxTemperatureC = 38
        let back = try JSONDecoder().decode(ChargeSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func missingFieldsTakeTheirDefaultsInsteadOfFailing() throws {
        // As saved by an older version that had fewer settings.
        let s = try decode(#"{"chargeLimit": 70, "sailingEnabled": true}"#)
        #expect(s.chargeLimit == 70 && s.sailingEnabled)
        #expect(s.sailingRange == ChargeSettings.defaults.sailingRange)
        #expect(s.maxTemperatureC == ChargeSettings.defaults.maxTemperatureC)
        #expect(s.automaticDischarge == false)
        #expect(try decode("{}") == ChargeSettings.defaults)
    }

    /// One field of the wrong type (a hand edit, a future version) costs that field, not every setting.
    @Test func aWronglyTypedFieldKeepsTheRest() throws {
        let s = try decode(#"{"chargeLimit": "eighty", "automaticDischarge": true, "maxTemperatureC": 38}"#)
        #expect(s.chargeLimit == ChargeSettings.defaults.chargeLimit)
        #expect(s.automaticDischarge && s.maxTemperatureC == 38)
    }

    /// A saved weekly task with a day outside 1–7 (a hand edit) doesn't crash the schedule's title.
    @Test func aWeekdayOutOfRangeDoesntCrash() {
        #expect(RepeatRule.weekly([2, 9, 0]).title == "Weekly on Mon")
    }

    @Test func outOfRangeValuesAreClampedOnLoad() throws {
        let s = try decode(#"{"chargeLimit": 5, "sailingRange": 90, "maxTemperatureC": 99, "calibrationLowPercent": 1}"#)
        #expect(s.chargeLimit == ChargeSettings.limitRange.lowerBound)
        #expect(s.sailingRange == ChargeSettings.sailingRangeBounds.upperBound)
        #expect(s.maxTemperatureC == ChargeSettings.temperatureBounds.upperBound)
        #expect(s.calibrationLowPercent == ChargeController.minimumDischargeTarget)
    }
}
