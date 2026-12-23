import Foundation
import Testing

/// Any app or web page can open a `plateau://` link. One that keeps the Mac awake with no end time, ends a
/// running calibration or switches a setting off asks first, and Return never allows a link.
@Suite("Links that keep the Mac awake, end a calibration or switch a setting off ask first")
@MainActor
struct LinkQuestionTests {
    /// The fake Mac must outlive the model: its hooks hold it unowned.
    func start() -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true))
        let model = mac.launch()
        return (mac, model)
    }

    func open(_ link: String, in model: AppModel) throws { model.handle(url: try #require(URL(string: link))) }

    @Test func aKeepAwakeLinkWithNoEndTimeRunsOnlyWhenAllowed() throws {
        let (mac, model) = start()
        defer { withExtendedLifetime(mac) {} }
        var asked: [String] = []
        model.confirmLink = { asked.append($0); return false }
        try open("plateau://awake/on", in: model)
        #expect(asked == ["Keep the Mac awake until turned off (it won't sleep when idle, on battery too)"])
        #expect(!model.sleepControl.isOn, "refused: nothing is held")
        #expect(model.lastActionMessage == "Link not followed: plateau://awake/on")
        model.confirmLink = { asked.append($0); return true }
        try open("plateau://awake/on", in: model)
        #expect(asked.count == 2)
        #expect(model.sleepControl.isOn && model.sleepControl.endsAt == nil, "allowed: awake until turned off")
    }

    @Test func aStopLinkEndsARunningCalibrationOnlyWhenAllowed() throws {
        let (mac, model) = start()
        defer { withExtendedLifetime(mac) {} }
        model.startCalibration()
        let started = try #require(model.controller.calibration).startedAt
        mac.run(60, model: model)
        var asked: [String] = []
        model.confirmLink = { asked.append($0); return false }
        try open("plateau://stop", in: model)
        #expect(asked == ["Stop the calibration that is running (it can't be resumed)"])
        #expect(model.controller.calibration?.startedAt == started, "refused: the same run carries on")
        #expect(model.lastActionMessage == "Link not followed: plateau://stop")
        model.confirmLink = { asked.append($0); return true }
        try open("plateau://stop", in: model)
        #expect(asked.count == 2)
        #expect(model.controller.calibration == nil, "allowed: stopped")
    }

    /// Stopping an automatic discharge switches its setting off for good.
    @Test func aStopLinkSwitchesAutomaticDischargeOffOnlyWhenAllowed() throws {
        let (mac, model) = start()
        defer { withExtendedLifetime(mac) {} }
        mac.level.percent = 95
        model.settings.automaticDischarge = true
        mac.run(20, model: model)
        try #require(model.automaticDischargeRunning)
        var asked: [String] = []
        model.confirmLink = { asked.append($0); return false }
        try open("plateau://stop", in: model)
        #expect(asked == ["Stop the discharge and switch Automatic discharge off"])
        #expect(model.settings.automaticDischarge && model.automaticDischargeRunning)
        model.confirmLink = { _ in true }
        try open("plateau://stop", in: model)
        #expect(!model.settings.automaticDischarge)
    }

    /// The link is acted on by its first words, whatever follows them, so it asks by its first words too.
    @Test func theSameLinksWithMoreAfterThemStillAsk() throws {
        let (mac, model) = start()
        defer { withExtendedLifetime(mac) {} }
        var asked = 0
        model.confirmLink = { _ in asked += 1; return false }
        try open("plateau://awake/on/now?for=ever#x", in: model)
        #expect(asked == 1 && !model.sleepControl.isOn)
        model.startCalibration()
        try #require(model.controller.calibration != nil)
        try open("plateau://stop/now?and=then#x", in: model)
        #expect(asked == 2 && model.controller.calibration != nil)
    }

    /// The question as the alert shows it. A link can arrive while you're typing, so the button Return
    /// presses is Cancel, and Allow answers to no key.
    @Test func returnPressesCancelNeverAllow() {
        let question = AppModel.linkQuestion("Top up to 100%")
        #expect(question.title == "Top up to 100%?")
        #expect(question.text == "Another app or a web page opened a Plateau link asking for this.")
        #expect(question.buttons == ["Allow", "Cancel"], "the first button is the one that allows")
        #expect(question.defaultButton == "Cancel")
        #expect(question.key(for: "Cancel") == "\r")
        #expect(question.key(for: "Allow") == "")
    }

    /// Guard (passes before and after): what only puts things back to normal, or keeps the Mac awake for
    /// a set time, still runs with no question.
    @Test func returningToNormalAndASetTimeAwakeDontAsk() throws {
        let (mac, model) = start()
        defer { withExtendedLifetime(mac) {} }
        model.confirmLink = { what in Issue.record("asked: \(what)"); return false }
        for (minutes, seconds) in [(30, 1800.0), (60, 3600.0), (180, 10800.0)] {
            try open("plateau://awake/\(minutes)", in: model)
            #expect(model.sleepControl.remaining(now: mac.now) == seconds)
        }
        try open("plateau://awake/off", in: model)
        #expect(!model.sleepControl.isOn)
        #expect(model.startDischarge(to: 40) == nil)
        try open("plateau://stop", in: model)
        #expect(model.controller.manualDischargeTarget == nil, "a discharge is stopped without asking")
        #expect(model.lastActionMessage == nil)
    }

    /// Guard (passes before and after): of the other links, only `calibrate` ends a running calibration,
    /// by starting one over, and it asked already. The rest leave the run alone, allowed or not.
    @Test func ofTheOtherLinksOnlyCalibrateEndsARunningCalibrationAndItAsks() throws {
        let (mac, model) = start()
        defer { withExtendedLifetime(mac) {} }
        model.startCalibration()
        let started = try #require(model.controller.calibration).startedAt
        mac.run(60, model: model)
        model.confirmLink = { _ in true }
        for link in ["discharge/40", "topup", "limit/70", "pause", "lowpower/1", "lowpower/0", "awake/60", "awake/off", "nonsense"] {
            try open("plateau://\(link)", in: model)
            #expect(model.controller.calibration?.startedAt == started, "\(link) left the run alone")
        }
        var asked: [String] = []
        model.confirmLink = { asked.append($0); return false }
        try open("plateau://calibrate", in: model)
        #expect(asked == ["Start a calibration run (charge to 100%, discharge, charge again)"])
        #expect(model.controller.calibration?.startedAt == started, "refused: the same run carries on")
        model.confirmLink = { _ in true }
        try open("plateau://calibrate", in: model)
        #expect(model.controller.calibration?.startedAt == mac.now, "allowed: a new run, from the first step")
    }
}

@Suite("What a link's question and answer say")
@MainActor
struct LinkWordingTests {
    /// The question names the limit that will be set.
    @Test func aLinkBelowMacOSsRangeNamesTheLimitThatWillBeSet() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 90)
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true), macOSLimit: prefs)
        let model = mac.launch(limit: prefs, running: 10)
        #expect(model.canSetMacOSLimit)
        var asked: String?
        model.confirmLink = { asked = $0; return true }
        model.handle(url: try #require(URL(string: "plateau://limit/40")))
        #expect(asked?.hasPrefix("Set the charge limit to 50% (asked for 40%") == true, "\(asked ?? "nil")")
        #expect(AppModel.linkDescription(["limit", "70"]) == "Set the charge limit to 70%", "Plateau's own limit takes 70")
    }

    @Test func aLinkBelowPlateausRangeNamesTheLimitSet() throws {
        let mac = FakeMac()
        let model = mac.launch()
        model.simulation = true
        var asked: String?
        model.confirmLink = { asked = $0; return true }
        model.handle(url: try #require(URL(string: "plateau://limit/5")))
        let low = model.limitInputRange.lowerBound
        #expect(asked?.hasPrefix("Set the charge limit to \(low)% (asked for 5%") == true, "\(asked ?? "nil")")
    }

    @Test func aBlockedLimitLinkIsntAskedAbout() throws {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let mac = FakeMac(policy: WritePolicy(), macOSLimit: prefs)
        let model = mac.launch(limit: prefs)
        var asked = false
        model.confirmLink = { _ in asked = true; return true }
        model.handle(url: try #require(URL(string: "plateau://limit/90")))
        #expect(!asked)
        #expect(model.lastActionMessage?.contains("System Settings → Battery") == true)
    }

    @Test func aLongUnknownLinkIsShortenedInTheMessage() {
        let mac = FakeMac()
        let model = mac.launch()
        let long = "plateau://" + String(repeating: "x", count: 3000)
        model.handle(url: URL(string: long)!)
        let message = model.lastActionMessage ?? ""
        #expect(message.hasPrefix("Unknown link: plateau://xxx"))
        #expect(message.count <= "Unknown link: ".count + 60)
        #expect(message.hasSuffix("\u{2026}"))
        model.handle(url: URL(string: "plateau://awake/" + String(repeating: "9", count: 500))!)
        #expect((model.lastActionMessage ?? "").count <= "Keep-awake links take 30, 60, 180, on or off: ".count + 60)
        #expect(AppModel.shortLink(URL(string: "plateau://topup")!) == "plateau://topup")
        withExtendedLifetime(mac) {}
    }
}
