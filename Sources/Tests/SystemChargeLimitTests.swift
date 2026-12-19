import Foundation
import Testing

/// Text in the shape `pmset -g battlimit` printed on this Mac on 2026-12-17 (owner PIDs made up).
let battlimitTwoEntries = """
Battery level limits:
(
        {
        Terminated = 0;
        chargeSocLimitDrain = 1;
        chargeSocLimitIsEOC = 1;
        chargeSocLimitNoChargeToFull = 0;
        chargeSocLimitOwner = 4242;
        chargeSocLimitReason = manualChargeLimit;
        chargeSocLimitSoc = 80;
    },
        {
        Terminated = 0;
        chargeSocLimitDrain = 1;
        chargeSocLimitIsEOC = 1;
        chargeSocLimitNoChargeToFull = 0;
        chargeSocLimitOwner = 0;
        chargeSocLimitReason = manualChargeLimit;
        chargeSocLimitSoc = 80;
    }
)
"""

@Suite("macOS charge limit (pmset -g battlimit)")
struct SystemChargeLimitTests {
    @Test func readsTheLimitThisMacReported() {
        let l = SystemChargeLimit.parse(battlimitTwoEntries)
        #expect(l.effectiveLimit == 80)
        #expect(l.isManual)
        #expect(l.summary == "macOS Charge Limit is holding 80%.")
        guard case .limits(let entries) = l.reading else { Issue.record("expected entries"); return }
        #expect(entries.count == 2)
        #expect(entries[0] == .init(soc: 80, reason: "manualChargeLimit", terminated: false, drain: true))
    }

    @Test func noLimitsIsNotTheSameAsUnknown() {
        let none = SystemChargeLimit.parse("No battery level limits set\n")
        #expect(none.reading == .none && none.effectiveLimit == nil)
        #expect(none.summary == "macOS isn't limiting the charge.")
        #expect(none.summary(onCharger: true) == "macOS isn't limiting the charge.")
        #expect(none.summary(onCharger: nil) == "macOS isn't limiting the charge.")
        #expect(none.summary(onCharger: false).hasPrefix("macOS isn't reporting its Charge Limit on battery right now"))
        for junk in ["", "pmset: unknown option battlimit", "Battery level limits:\n(\n)\n"] {
            let u = SystemChargeLimit.parse(junk)
            guard case .unknown = u.reading else { Issue.record("\(junk.debugDescription) should be unknown"); continue }
            #expect(u.effectiveLimit == nil)
            #expect(u.summary == "Couldn't read macOS's charge limit.")
        }
    }

    @Test func terminatedAndInsaneEntriesDontCount() {
        let text = battlimitTwoEntries
            .replacingOccurrences(of: "Terminated = 0;\n        chargeSocLimitDrain = 1;\n        chargeSocLimitIsEOC = 1;\n        chargeSocLimitNoChargeToFull = 0;\n        chargeSocLimitOwner = 4242;",
                                  with: "Terminated = 1;\n        chargeSocLimitOwner = 4242;")
            .replacingOccurrences(of: "chargeSocLimitOwner = 0;\n        chargeSocLimitReason = manualChargeLimit;\n        chargeSocLimitSoc = 80;",
                                  with: "chargeSocLimitOwner = 0;\n        chargeSocLimitReason = manualChargeLimit;\n        chargeSocLimitSoc = 0;")
        let l = SystemChargeLimit.parse(text)
        guard case .limits(let entries) = l.reading else { Issue.record("expected entries"); return }
        #expect(entries.count == 2 && entries[0].terminated == true && entries[1].soc == 0)
        #expect(l.effectiveLimit == nil, "a terminated entry and a 0% entry are both ignored")
        #expect(!l.isManual)
    }

    @Test func theLowestActiveLimitWinsAndOtherReasonsAreNotManual() {
        let text = """
        Battery level limits:
        (
            {
            chargeSocLimitReason = optimizedCharging;
            chargeSocLimitSoc = 85;
            },
            {
            chargeSocLimitReason = "manualChargeLimit";
            chargeSocLimitSoc = 90;
            }
        )
        """
        let l = SystemChargeLimit.parse(text)
        #expect(l.effectiveLimit == 85)
        #expect(!l.isManual, "the limit in force comes from a non-manual reason")
        #expect(l.summary == "macOS is holding the charge at 85%.")
    }

    @Test func ownerProcessIDsAreNotKept() {
        let l = SystemChargeLimit.parse(battlimitTwoEntries)
        #expect(!String(describing: l).contains("4242"))
    }
}

@Suite("The app with macOS's Charge Limit in force")
@MainActor
struct MacOSLimitAppTests {
    /// A Mac with no charge-inhibit key whose macOS holds 80%, and Plateau's own setting at 60%.
    func start(_ mac: FakeMac, reading: @escaping () -> SystemChargeLimit = { SystemChargeLimit.parse(battlimitTwoEntries) }) -> AppModel {
        var hooks = mac.hooks
        hooks.readSystemLimit = reading
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.settings.chargeLimit = 60
        model.start()
        return model
    }

    @Test func macOSsNumberIsTheOneInForceAndPlateausSettingIsKept() {
        let mac = FakeMac()
        mac.level.percent = 70
        let model = start(mac)
        #expect(model.probe.chargeInhibit == nil)
        #expect(model.limitHeldByMacOS && model.limitInForce == 80)
        #expect(model.requested.allowCharging, "70% is below macOS's 80%; Plateau's 60% must not ask for a pause")
        #expect(model.notices.isEmpty)
        #expect(model.settings.chargeLimit == 60, "the saved preference is untouched")
        model.setLimit(50)
        #expect(model.settings.chargeLimit == 60, "the limit controls do nothing while macOS holds the limit")
        #expect(model.perform(.setChargeLimit(50)).hasPrefix("Skipped: macOS's Charge Limit (80%)"))
        #expect(model.perform(.pauseCharging).hasPrefix("Skipped"))
        #expect(model.settings.chargeLimit == 60)
    }

    @Test func atMacOSsLimitThereIsNothingToExplain() {
        let mac = FakeMac()
        mac.level.percent = 80
        let model = start(mac)
        #expect(!model.requested.allowCharging, "Plateau also wants charging paused at the limit")
        #expect(model.isEnforced, "macOS is pausing it, so nothing is left undone")
        #expect(model.notices.isEmpty)
    }

    /// Sailing would hold 75–80%, a pause below macOS's limit that only macOS could make; it can't run
    /// here, so its saved setting and heat protection's don't steer the rules (both switches show off).
    @Test func savedSailingAndHeatProtectionDoNothingWhereOnlyMacOSPauses() {
        let mac = FakeMac()
        mac.level.percent = 76
        let model = start(mac)
        model.settings.sailingEnabled = true
        model.settings.heatProtectionEnabled = true
        model.controller = ChargeController()
        mac.level.percent = 80
        model.tick()
        mac.level.percent = 77
        model.tick()
        #expect(model.requested.allowCharging)
        #expect(model.isEnforced)
        #expect(!model.notices.contains { $0.contains("pause charging") })
    }

    /// The two sleep settings can't run here either (no pause, so no limit Plateau holds itself).
    @Test func savedSleepSettingsDoNothingWhereOnlyMacOSPauses() {
        let mac = FakeMac()
        mac.level.percent = 60
        let model = start(mac)
        model.settings.stopChargingWhenSleeping = true
        model.settings.preventSleepUntilLimit = true
        model.controller = ChargeController()
        model.tick()
        #expect(!model.requested.preventSleep, "no power assertion for a feature that shows off")
        model.systemWillSleep()
        #expect(model.requested.allowCharging, "no pause before sleep that only macOS could make")
        #expect(!model.notices.contains { $0.contains("pause charging") })
        model.systemDidWake()
    }

    /// Heat protection on its own: a hot battery below the limit asks for no pause it can't make.
    @Test func savedHeatProtectionDoesNothingOnAHotBatteryWhereOnlyMacOSPauses() {
        let mac = FakeMac()
        mac.level.percent = 70
        mac.temperatureC = 45
        let model = start(mac)
        model.settings.heatProtectionEnabled = true
        model.settings.maxTemperatureC = 35
        model.controller = ChargeController()
        model.tick()
        mac.now += 60
        model.tick()
        #expect(model.requested.allowCharging, "45 °C is above 35 °C, but heat protection can't run here")
        #expect(!model.notices.contains { $0.contains("pause charging") })
    }

    @Test func oneFailedReadDoesNotUnlockTheLimitButALongFailureDoes() {
        let mac = FakeMac()
        var failing = false
        let model = start(mac) { failing ? SystemChargeLimit(.unknown("pmset timed out")) : SystemChargeLimit.parse(battlimitTwoEntries) }
        #expect(model.limitHeldByMacOS)
        failing = true
        mac.run(65, model: model)
        #expect(model.limitHeldByMacOS && model.limitInForce == 80, "a failed re-read keeps the last good reading")
        mac.run(AppModel.systemLimitGrace, model: model)
        #expect(!model.limitHeldByMacOS, "after the grace period an unknown reading is shown as unknown")
        #expect(model.systemLimit?.isUnknown == true)
        #expect(model.limitInForce == 60)
    }

    @Test func calibrationIsRefusedWhileMacOSWouldStopItAt80() {
        let mac = FakeMac()
        let model = start(mac)
        #expect(model.calibrationBlockers.contains { $0.contains("80% Charge Limit would stop the charge to 100%") })
        model.startCalibration()
        #expect(model.controller.calibration == nil)
        #expect(model.lastActionMessage == "Calibration didn't start: \(model.calibrationBlocker!.lowercasedFirst).")
    }

    @Test func noReadingMeansPlateausOwnLimit() {
        let mac = FakeMac()
        let model = start(mac) { SystemChargeLimit(.none) }
        #expect(!model.limitHeldByMacOS && model.limitInForce == 60)
        #expect(model.feature("Charge limit")?.state == .unsupported)
    }
}
