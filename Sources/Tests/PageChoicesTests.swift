import Foundation
import Testing

/// UX audit #13: the Schedule form's actions say when this Mac can't do them, and the Shortcuts page
/// says what each link does.
@Suite("Schedule actions and Shortcuts links say what this Mac can do")
@MainActor
struct PageChoicesTests {
    func start(policy: WritePolicy, helper: Bool = true,
               prefs: FakeMacOSLimit? = FakeMacOSLimit(state: 1, limit: 80)) -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: policy, macOSLimit: prefs)
        if !helper { mac.installed = false; mac.helperDown = true }
        var hooks = mac.hooks
        if let prefs { hooks.readSystemLimit = { prefs.limitReading } }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return (mac, model)
    }

    @Test func withoutTheHelperEachActionThatNeedsItSaysSo() {
        let (mac, model) = start(policy: WritePolicy(), helper: false)
        defer { withExtendedLifetime(mac) {} }
        let notes = Dictionary(uniqueKeysWithValues: model.scheduleChoices.map { ($0.kind, $0.note) })
        // Top up's state is the feature matrix's (Capabilities.swift); whatever it is, the menu says it.
        #expect(notes[.topUp] == .some(model.unavailableReason(.topUp).short.lowercasedFirst))
        #expect(notes[.discharge] == "needs helper")
        #expect(notes[.calibrate] == "needs helper")
        #expect(notes[.lowPowerOn] == "needs helper")
        #expect(notes[.lowPowerOff] == "needs helper")
        #expect(model.scheduleChoices.first { $0.kind == .calibrate }?.label == "Calibrate (needs helper)")
    }

    /// A marked action is one the form's hint also warns about: the two come from the same checks.
    @Test(arguments: [false, true])
    func aMarkedActionAlwaysHasAHint(helper: Bool) {
        let (mac, model) = start(policy: WritePolicy(), helper: helper)
        defer { withExtendedLifetime(mac) {} }
        let marked = model.scheduleChoices.filter { $0.note != nil }
        #expect(!marked.isEmpty)
        for choice in marked {
            #expect(model.scheduleHint(for: choice.kind.action(percent: 80)) != nil, "\(choice.kind) is marked, so the form warns too")
        }
    }

    @Test func withEveryCheckPassedNothingIsMarked() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true, powerMode: true))
        defer { withExtendedLifetime(mac) {} }
        #expect(model.canSetMacOSLimit)
        #expect(model.scheduleChoices.allSatisfy { $0.note == nil })
    }

    /// "Set limit to the current charge" as a task is always skipped where macOS holds the limit
    /// (`perform`), so on a real Mac the form doesn't offer it. The simulator, which holds a limit of its
    /// own, still does.
    @Test func setLimitToTheCurrentChargeIsOfferedOnlyWhereItCanRun() {
        for policy in [WritePolicy(), WritePolicy(adapterControl: true, macOSChargeLimit: true, powerMode: true)] {
            let (mac, model) = start(policy: policy)
            defer { withExtendedLifetime(mac) {} }
            #expect(!model.scheduleChoices.contains { $0.kind == .limitToCurrentCharge })
            #expect(model.perform(.pauseCharging).hasPrefix("Skipped"), "and a task saved earlier is skipped")
        }
        let sim = AppModel(launchMode: .simulationOnly, persist: false)
        #expect(sim.scheduleChoices.map(\.kind) == ScheduleActionKind.allCases)
        #expect(sim.scheduleChoices.allSatisfy { $0.note == nil })
    }

    @Test func eachKindBuildsItsAction() {
        #expect(ScheduleActionKind.setLimit.action(percent: 85) == .setChargeLimit(85))
        #expect(ScheduleActionKind.discharge.action(percent: 50) == .dischargeTo(50))
        #expect(ScheduleActionKind.calibrate.action(percent: 50) == .startCalibration)
        #expect(ScheduleActionKind.topUp.action(percent: 50) == .topUp)
        #expect(ScheduleActionKind.limitToCurrentCharge.action(percent: 50) == .pauseCharging)
        #expect(ScheduleActionKind.lowPowerOn.action(percent: 50) == .lowPowerMode(true))
        #expect(ScheduleActionKind.lowPowerOff.action(percent: 50) == .lowPowerMode(false))
        // The form's words are the task's words without the value.
        for kind in ScheduleActionKind.allCases {
            #expect(kind.action(percent: 80).title.hasPrefix(kind.title), "\(kind)")
        }
        #expect(ScheduleActionKind.allCases.filter(\.takesPercent) == [.setLimit, .discharge])
    }

    /// A saved task's line says the same as the form would for its action.
    @Test func aSavedTaskSaysWhatTheFormSays() {
        let (mac, model) = start(policy: WritePolicy(), helper: false)
        defer { withExtendedLifetime(mac) {} }
        for choice in model.scheduleChoices {
            #expect(model.scheduleNote(for: choice.kind.action(percent: 80)) == choice.note, "\(choice.kind)")
        }
        #expect(model.scheduleNote(for: .pauseCharging) == "skipped on this Mac", "one saved before it was taken off the form")
        let sim = AppModel(launchMode: .simulationOnly, persist: false)
        #expect(sim.scheduleNote(for: .pauseCharging) == nil)
        for action in [ScheduleAction.setChargeLimit(90), .startCalibration, .topUp, .pauseCharging, .dischargeTo(40),
                       .lowPowerMode(true), .lowPowerMode(false)] {
            #expect(ScheduleActionKind(action).action(percent: 90).title.hasPrefix(ScheduleActionKind(action).title))
        }
        #expect(ScheduleActionKind(.dischargeTo(40)) == .discharge)
        #expect(ScheduleActionKind(.lowPowerMode(false)) == .lowPowerOff)
    }

    /// Every link the Shortcuts page lists is one Plateau follows, with words saying what it does.
    @Test func everyListedLinkIsKnownAndDescribed() throws {
        let (mac, model) = start(policy: WritePolicy())
        defer { withExtendedLifetime(mac) {} }
        model.confirmLink = { _ in false }       // nothing listed changes anything here
        let links = model.shortcutLinks
        #expect(Set(links.map(\.link)).count == links.count, "no link twice")
        for entry in links {
            #expect(entry.link.hasPrefix("plateau://"))
            #expect(!entry.summary.isEmpty && entry.summary.hasSuffix("."), "\(entry.link)")
            #expect(!entry.summary.contains("plateau://"), "\(entry.link): the link itself is shown beside it")
            model.dismissActionMessage()
            model.handle(url: try #require(URL(string: entry.link)))
            let said = model.lastActionMessage ?? ""
            #expect(!said.hasPrefix("Unknown link") && !said.hasPrefix("Keep-awake links take"), "\(entry.link): \(said)")
        }
        model.sleepControl.stop()
    }

    /// Where macOS's Charge Limit is Plateau's to set, it takes 50% to 100%: the limit and pause links
    /// say so, rather than promise a limit or "the charge right now" below 50%.
    @Test func limitLinksNameTheLimitsThisMacTakes() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true, powerMode: true))
        defer { withExtendedLifetime(mac) {} }
        #expect(model.canSetMacOSLimit)
        let summary = Dictionary(uniqueKeysWithValues: model.shortcutLinks.map { ($0.link, $0.summary) })
        #expect(summary["plateau://limit/80"]?.hasSuffix("from 50% to 100%, in steps of 5%.") == true)
        #expect(summary["plateau://pause"] == "Sets the charge limit to the charge right now, rounded down to a step of 5%, or to 50% if the charge is lower. It stays there until you change it.")
        // Held by macOS, not yet Plateau's to set: still macOS's range, never 20%.
        let (mac2, held) = start(policy: WritePolicy(), helper: false)
        defer { withExtendedLifetime(mac2) {} }
        #expect(held.limitHeldByMacOS && !held.canSetMacOSLimit)
        #expect(held.shortcutLinks.first { $0.link == "plateau://limit/80" }?.summary.hasSuffix("from 50% to 100%, in steps of 5%.") == true)
        let sim = AppModel(launchMode: .simulationOnly, persist: false)
        #expect(sim.shortcutLinks.first { $0.link == "plateau://limit/80" }?.summary.hasSuffix("from 20% to 100%.") == true)
    }

    @Test func linksNameTheFeatureTheyNeed() {
        let features = Dictionary(uniqueKeysWithValues: ShortcutLink.all(limitRange: 80...100).map { ($0.link, $0.feature) })
        #expect(features["plateau://limit/80"] == .chargeLimit)
        #expect(features["plateau://discharge/50"] == .discharge)
        #expect(features["plateau://topup"] == .topUp)
        #expect(features["plateau://calibrate"] == .calibration)
        #expect(features["plateau://lowpower/1"] == .lowPowerMode)
        #expect(features["plateau://stop"] == .some(nil), "stopping needs nothing")
        #expect(features["plateau://awake/60"] == .some(nil))
        #expect(features["plateau://pause"] == .chargeLimit)
    }
}

/// UX audit #9: the Calibration page says once why calibration can't start, and offers the way on.
@Suite("Calibration page: one reason, one way on")
@MainActor
struct CalibrationNoticeTests {
    func start(policy: WritePolicy, helper: Bool = true,
               prefs: FakeMacOSLimit? = FakeMacOSLimit(state: 1, limit: 80)) -> (FakeMac, AppModel) {
        let mac = FakeMac(policy: policy, macOSLimit: prefs)
        if !helper { mac.installed = false; mac.helperDown = true }
        var hooks = mac.hooks
        if let prefs { hooks.readSystemLimit = { prefs.limitReading } }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        return (mac, model)
    }

    @Test func withoutTheHelperItNamesTheHelperAndLeadsThere() {
        let (mac, model) = start(policy: WritePolicy(), helper: false)
        defer { withExtendedLifetime(mac) {} }
        #expect(model.feature(.calibration)?.state == .needsHelper)
        let notice = model.calibrationNotice(helper: .notInstalled)
        #expect(notice == PageNotice(text: "Calibration needs Plateau's helper, then the charger switch check on this Mac.",
                                     action: .showHelper, actionTitle: "Install helper…"))
        // Installed before: its checks may have passed already, so only the helper is named.
        #expect(model.calibrationNotice(helper: .stopped) == PageNotice(text: "Calibration needs Plateau's helper, which isn't running.",
                                                                        action: .showHelper, actionTitle: "Start helper…"))
        #expect(model.calibrationNotice(helper: .differentCode) == PageNotice(text: "Calibration needs the helper that comes with this version of Plateau.",
                                                                              action: .showHelper, actionTitle: "Update helper…"))
        #expect(model.calibrationNotice(helper: .unused)?.actionTitle == "Show helper")
    }

    /// Installed, but the charger switch check hasn't passed: nothing to install. Both lines name the
    /// check as the setup list does.
    @Test func withTheHelperButNoChargerControlItLeadsToSetup() {
        let (mac, model) = start(policy: WritePolicy())
        defer { withExtendedLifetime(mac) {} }
        #expect(model.feature(.calibration)?.state == .writeDisabled)
        let notice = model.calibrationNotice(helper: .running)
        #expect(notice?.text == "Calibration waits for the charger switch check on this Mac.")
        #expect(notice?.action == .showHelper)
        #expect(notice?.actionTitle == "Show setup")
    }

    @Test func macOSsLimitInTheWayLeadsToBatterySettings() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true))
        defer { withExtendedLifetime(mac) {} }
        #expect(model.limitHeldByMacOS && !model.canSetMacOSLimit)
        let notice = model.calibrationNotice(helper: .running)
        #expect(notice?.text == "Calibration can't start: \(model.calibrationBlocker?.lowercasedFirst ?? "")." )
        #expect(notice?.action == .batterySettings)
        #expect(notice?.actionTitle == "Battery Settings…")
    }

    @Test func nothingToSayWhenItCanStartOrIsRunning() {
        let (mac, model) = start(policy: WritePolicy(adapterControl: true, macOSChargeLimit: true))
        defer { withExtendedLifetime(mac) {} }
        #expect(model.calibrationBlocker == nil)
        #expect(model.calibrationNotice(helper: .running) == nil)
        let (mac2, blocked) = start(policy: WritePolicy(), helper: false)
        defer { withExtendedLifetime(mac2) {} }
        blocked.controller.calibration = CalibrationRun(startedAt: mac2.now, lowTarget: 10)
        #expect(blocked.calibrationNotice(helper: .notInstalled) == nil, "a run that's on shows its progress instead")
    }

    @Test func theSimulatorHasNothingToSay() {
        let sim = AppModel(launchMode: .simulationOnly, persist: false)
        #expect(sim.calibrationNotice(helper: .unused) == nil)
    }
}
