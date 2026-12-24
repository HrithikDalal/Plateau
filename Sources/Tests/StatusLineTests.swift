import Foundation
import Testing

@Suite("Reason line and limit input")
struct StatusLineTests {
    typealias P = StatusLine.Physical

    /// 2026-12-21: macOS's limit lowered to 80% at 85%; macOS ran the Mac on battery (charger 0.2 W) to 80%.
    @Test func macOSLoweringNeedsEveryPartOfWhatWasSeen() {
        let seen = P(percent: 85, pluggedIn: true, charging: false, drawingOnBattery: true)
        func lowering(_ p: P = seen, limit: Int? = 80, watts: Double? = 0.2, plateauOff: Bool = false) -> Bool {
            MacOSLowering.isHappening(p, macOSLimit: limit, chargerInputW: watts, plateauChargerOff: plateauOff)
        }
        #expect(lowering())
        #expect(lowering(watts: 2.0), "at the threshold still counts as idle")
        #expect(!lowering(watts: 2.1), "a charger giving power is a weak charger: battery assisting")
        #expect(!lowering(watts: nil), "without the charger's input a weak charger looks the same")
        #expect(!lowering(limit: nil), "no macOS limit, nothing to come down to")
        #expect(!lowering(P(percent: 80, pluggedIn: true, charging: false, drawingOnBattery: true)), "at the limit")
        #expect(!lowering(P(percent: 79, pluggedIn: true, charging: false, drawingOnBattery: true)), "below the limit")
        #expect(!lowering(P(percent: 85, pluggedIn: true, charging: false, drawingOnBattery: false)), "not drawing on the battery")
        #expect(!lowering(P(percent: 85, pluggedIn: false, charging: false, drawingOnBattery: true)), "unplugged")
        #expect(!lowering(plateauOff: true), "Plateau's own discharge")
    }

    @Test func enforcedReasonIsKeptWhenItIsTrue() {
        let p = P(percent: 80, pluggedIn: true, charging: false, drawingOnBattery: false)
        #expect(StatusLine.reason(requested: "At the 80% limit, running from the charger", mode: .holding,
                                  enforced: true, limit: 80, physical: p) == "At the 80% limit, running from the charger")
    }

    /// 85% with an 80% limit held by macOS must not say "At the 80% limit".
    @Test func aboveTheLimitIsNeverCalledAtTheLimit() {
        let p = P(percent: 85, pluggedIn: true, charging: false, drawingOnBattery: false)
        for enforced in [true, false] {
            let line = StatusLine.reason(requested: "At the 80% limit, running from the charger", mode: .holding,
                                         enforced: enforced, limit: 80, physical: p)
            #expect(line == "Above the 80% limit, not charging", "enforced: \(enforced)")
        }
    }

    @Test func notEnforcedDescribesWhatTheBatteryIsDoing() {
        func line(_ p: P, limit: Int = 80) -> String {
            StatusLine.reason(requested: "At the \(limit)% limit, running from the charger", mode: .holding, enforced: false, limit: limit, physical: p)
        }
        #expect(line(P(percent: 85, pluggedIn: true, charging: true, drawingOnBattery: false)) == "Charging past the 80% limit")
        #expect(line(P(percent: 60, pluggedIn: true, charging: true, drawingOnBattery: false)) == "Charging toward the 80% limit")
        #expect(line(P(percent: 60, pluggedIn: true, charging: false, drawingOnBattery: false)) == "Below the 80% limit, not charging")
        #expect(line(P(percent: 80, pluggedIn: true, charging: false, drawingOnBattery: false)) == "At the 80% limit, not charging")
        #expect(line(P(percent: 85, pluggedIn: false, charging: false, drawingOnBattery: false)) == "On battery")
        #expect(line(P(percent: 85, pluggedIn: true, charging: false, drawingOnBattery: true)) == "Plugged in, the battery is powering the Mac")
        #expect(line(P(percent: 90, pluggedIn: true, charging: true, drawingOnBattery: false), limit: 100) == "Charging to 100%")
    }

    /// This Mac's everyday state: macOS holds 80%, the battery has dropped to 78% and macOS hasn't
    /// resumed charging. Plateau allows charging, so it counts as enforced, but "Charging to 80%" is false.
    @Test func enforcedChargingThatIsntHappeningIsDescribed() {
        let p = P(percent: 78, pluggedIn: true, charging: false, drawingOnBattery: false)
        #expect(StatusLine.reason(requested: "Charging to 80%", mode: .charging, enforced: true, limit: 80, physical: p)
                == "Below the 80% limit, not charging")
        #expect(!StatusLine.matches(.charging, limit: 80, physical: p))
        #expect(StatusLine.physicalMode(p) == .pausedByUser)
        let charging = P(percent: 78, pluggedIn: true, charging: true, drawingOnBattery: false)
        #expect(StatusLine.reason(requested: "Charging to 80%", mode: .charging, enforced: true, limit: 80, physical: charging)
                == "Charging to 80%")
    }

    @Test func modeMatchesOnlyWhatTheBatteryIsDoing() {
        let at = P(percent: 80, pluggedIn: true, charging: false, drawingOnBattery: false)
        let above = P(percent: 85, pluggedIn: true, charging: false, drawingOnBattery: false)
        let unplugged = P(percent: 85, pluggedIn: false, charging: false, drawingOnBattery: false)
        #expect(StatusLine.matches(.holding, limit: 80, physical: at))
        #expect(!StatusLine.matches(.holding, limit: 80, physical: above))
        #expect(StatusLine.physicalMode(above) == .pausedByUser)
        #expect(StatusLine.matches(.onBattery, limit: 80, physical: unplugged))
        #expect(StatusLine.physicalMode(unplugged) == .onBattery)
        #expect(StatusLine.matches(.discharging, limit: 80, physical: above), "a confirmed discharge is taken as given")
        #expect(StatusLine.matches(.heatPaused, limit: 80, physical: P(percent: 60, pluggedIn: true, charging: false, drawingOnBattery: false)))
        #expect(!StatusLine.matches(.heatPaused, limit: 80, physical: P(percent: 60, pluggedIn: true, charging: true, drawingOnBattery: false)))
    }

    @Test func notEnforcedNeverRepeatsTheLimitation() {
        for pct in [10, 79, 80, 81, 100] {
            for (plugged, charging, drawing) in [(true, true, false), (true, false, false), (false, false, false), (true, false, true)] {
                let l = StatusLine.reason(requested: "x", mode: .holding, enforced: false, limit: 80,
                                          physical: P(percent: pct, pluggedIn: plugged, charging: charging, drawingOnBattery: drawing))
                #expect(!l.contains("enforce") && !l.contains("can't"))
            }
        }
    }

    @Test func limitInputOffersOnlyWhatCanBeSet() {
        #expect(LimitInput.range(macOSLimit: true) == 50...100)
        #expect(LimitInput.macOSRange == SystemChargeLimit.settableRange, "the app offers what the helper accepts")
        #expect(LimitInput.range(macOSLimit: false) == ChargeSettings.limitRange)
        #expect(LimitInput.snap(23, range: 80...100, step: 5) == 80)
        #expect(LimitInput.snap(87.4, range: 80...100, step: 5) == 85)
        #expect(LimitInput.snap(87.6, range: 80...100, step: 5) == 90)
        #expect(LimitInput.snap(140, range: 80...100, step: 5) == 100)
        #expect(LimitInput.snap(5, range: ChargeSettings.limitRange, step: 1) == ChargeSettings.limitRange.lowerBound)
        #expect(LimitInput.snap(63.4, range: ChargeSettings.limitRange, step: 1) == 63)
    }

    /// The app's name keeps its capital.
    @Test func namesKeepTheirCapital() {
        #expect("Plateau can't read the battery".lowercasedFirst == "Plateau can't read the battery")
        #expect("Plug in first".lowercasedFirst == "plug in first")
    }
}
