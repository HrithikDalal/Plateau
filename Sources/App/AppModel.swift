import AppKit
import Foundation
import IOKit.pwr_mgt
import Observation

/// Test seam: where the app reads the battery, reaches the helper and tells the time. The real app
/// passes nil and uses IOKit, the helper socket and the clock; the tests pass fakes.
struct AppHooks {
    var probe: HardwareProbe
    var readBattery: (Date) -> BatterySnapshot?
    var helperInstalled: () -> Bool
    /// Sends one request; calls back on the main actor (the tests call back straight away).
    var sendToHelper: @MainActor (HelperRequest, @escaping @MainActor (Result<HelperResponse, Error>) -> Void) -> Void
    var now: () -> Date
    /// Replaces `pmset -g battlimit`. Nil means "not part of this test": the model reads nothing.
    var readSystemLimit: (() -> SystemChargeLimit)? = nil
    /// Replaces macOS's login items. Nil: launch at login is unavailable in this test.
    var loginItem: LoginItemControl? = nil
    /// Receives notifications instead of macOS. Nil: nothing is posted in this test.
    var notifier: NotificationPort? = nil
    /// Replaces `top`'s energy reading. Nil: an empty list in this test.
    var readEnergy: (() -> EnergyReading)? = nil
    /// Replaces `pmset -g custom`'s Energy Mode reading. Nil: nothing is read in this test.
    var readEnergyModes: (() -> EnergyModeReading?)? = nil
    /// Runs the Helper section's root actions instead of macOS's password prompt. Nil: no helper
    /// section in this test.
    var adminRunner: AdminRunner? = nil
    /// Replaces "is the helper's launchd file installed". Nil: it isn't, in this test.
    var helperFilesInstalled: (() -> Bool)? = nil
    /// Replaces the Mac's time zone. Nil: the real one.
    var timeZone: (() -> TimeZone)? = nil
}

/// Where the app's saved state is kept: `UserDefaults` in the app, an in-memory store in tests.
protocol StateStore: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ value: Any?, forKey key: String)
}
extension UserDefaults: StateStore {}

enum LaunchMode {
    /// Reads the real battery; writes only via the helper, and only what its policy allows.
    case normal
    /// Never opens IOKit, the SMC or the helper socket. Synthetic battery only. For safe UI testing.
    case simulationOnly
}

@Observable
@MainActor
final class AppModel {
    // MARK: Published state
    var snapshot: BatterySnapshot?
    var requested: ControlOutput = .passthrough {
        didSet {
            if requested.adapterEnabled { chargerOffAskedAt = nil }
            else if oldValue.adapterEnabled { chargerOffAskedAt = currentDate() }
            if !requested.adapterEnabled { chargerOnAskedAt = nil }
            else if !oldValue.adapterEnabled { chargerOnAskedAt = currentDate() }
        }
    }
    /// When Plateau last asked for the charger off; the "hasn't confirmed" notice waits
    /// `chargerOffNoticeDelay` for the helper's reply, so an ordinary wait doesn't flash it.
    private(set) var chargerOffAskedAt: Date?
    static let chargerOffNoticeDelay: TimeInterval = 2
    /// When Plateau last asked for the charger back on; "asked back on" waits as long, so an ordinary
    /// Stop doesn't flash it before the reply.
    private(set) var chargerOnAskedAt: Date?
    /// The last state sent to the helper asked for the charger on (a reset counts; a status poll sends
    /// no state).
    private(set) var lastSentAsksChargerOn = true
    /// When a request asking for the charger off last went out (nil once one asks for it on).
    private(set) var chargerOffLastSentAt: Date?
    /// How long after the last request the helper's watchdog may still hold the charger off: its 90 s
    /// of silence plus its 15 s tick.
    static let helperWatchdogCap: TimeInterval = 90 + 15

    /// The helper's confirmation has lapsed (counted from the last reply heard), but the helper counts from
    /// the last request it received and may still hold the charger off: the last request asked for it off,
    /// nothing has asked for it on since, the reading shows no outside power, and the watchdog can't have
    /// acted yet. Shown as switched off, not as unplugged. Display only.
    var chargerMayStillBeOff: Bool {
        guard !chargerHeldOff, !simulation, let at = chargerOffLastSentAt, snapshot?.isPluggedIn == false else { return false }
        let now = currentDate()
        return now >= at && now.timeIntervalSince(at) < Self.helperWatchdogCap
    }
    var notices: [String] = []
    /// Real conditions that need attention (solid, unlike `notices`, which say what isn't happening).
    var warnings: [String] {
        (batteryReadFailing ? [Self.batteryUnreadableNotice] : []) + (weakCharger.ratedWatts.map { [WeakChargerWatch.notice(watts: $0)] } ?? [])
    }
    /// The last battery read failed (normal mode). Settable for screenshots.
    var batteryReadFailing = false
    /// Reads have failed long enough that no reading is shown (`staleReadingGrace`): every action and
    /// the menu bar say so first, instead of reading "no reading" as "unplugged, nothing running".
    private(set) var readingLost = false
    /// The charger is rated below what the Mac draws (held for a minute; see `WeakChargerWatch`).
    /// Settable within the app only for screenshots, which can't wait a minute.
    var weakCharger = WeakChargerWatch()
    /// Saved on every change: a discharge or calibration stopped by hand must not come back after a crash
    /// or a kill before the next 5-minute save. (It changes on transitions, not every reading.)
    var controller = ChargeController() { didSet { if controller != oldValue { save() } } }
    /// The real battery's history, the one saved. The simulator keeps its own, in memory only: pretend
    /// readings never mix with real ones or reach the disk.
    var realHistory = BatteryHistory()
    private var simHistory = BatteryHistory()
    /// The history of the battery on screen: the simulator's while simulating, otherwise the real one.
    var history: BatteryHistory {
        get { simulation ? simHistory : realHistory }
        set { if simulation { simHistory = newValue } else { realHistory = newValue } }
    }
    var tasks: [ScheduledTask] = []
    var taskLog: [ScheduleLogEntry] = []
    /// The time zone the tasks' times are in (saved; nil in a state from before it was).
    var scheduleZone: String?
    /// What the app's own read-only probe found (or the simulation's pretend Mac).
    private var localProbe: HardwareProbe = .none
    /// The probe Plateau goes by. In normal mode, while the helper is connected, its probe's
    /// control mechanisms win (it runs as root and is what writes); the app's readings keep its own.
    var probe: HardwareProbe {
        get { launchMode == .normal ? localProbe.preferringControls(of: link.probeFromHelper) : localProbe }
        set { localProbe = newValue }
    }
    /// macOS's limit as read, and what a limit Plateau sent is waiting for.
    var macOSLimitTracker = MacOSLimitTracker()
    /// macOS's own charge limit (read-only, refreshed about once a minute in normal mode).
    var systemLimit: SystemChargeLimit? {
        get { macOSLimitTracker.reading }
        set { macOSLimitTracker.reading = newValue }
    }
    /// True while on battery, when `systemLimit` is an earlier report. On battery `pmset -g battlimit` can
    /// say "No battery level limits set" for hours although the limit is still set, and reports it again
    /// once the charger is in. What starts the silence isn't known.
    var macOSLimitFromEarlierReport: Bool { macOSLimitTracker.fromEarlierReport }
    /// The last limit macOS reported, saved with Plateau's state (`MacOSLimitTracker.ReportedLimit`).
    typealias ReportedLimit = MacOSLimitTracker.ReportedLimit
    var lastReportedLimit: ReportedLimit? {
        get { macOSLimitTracker.lastReported }
        set { macOSLimitTracker.lastReported = newValue }
    }
    /// Renderer-only: the macOS limit to pretend with `previewProbe`.
    var previewMacOSLimit: Int?
    /// Renderer-only: pretend the policy lets Plateau set macOS's limit and a change is on record.
    var previewMacOSLimitWritable = false
    /// The renderer's pretend trial of the limit.
    var previewLimitTrial: WritePolicy.Trial?
    /// The percentage macOS is holding, when it holds one. Never the real Mac's in the simulator.
    var macOSLimit: Int? {
        if previewProbe != nil { return previewMacOSLimit }
        return simulation ? nil : systemLimit?.effectiveLimit
    }
    /// macOS's own Charge Limit is the limit on this Mac: macOS reports a limit. Plateau then plans around
    /// macOS's number; it doesn't change it.
    var limitHeldByMacOS: Bool { realCapabilities && macOSLimit != nil }
    /// The limit actually in force: macOS's when it holds one, otherwise Plateau's setting.
    /// Plateau's own saved setting is left untouched either way.
    var limitInForce: Int {
        // During Top up, calibration or a pause macOS's limit is changed for a while; the limit is still the user's.
        // If Plateau can't send it back right now (helper gone, setting not allowed), show what macOS
        // really holds; `macOSLimitPutBackWaiting` explains the difference.
        if !simulation, let lifted = controller.macOSLimitLiftedFrom, canSetMacOSLimit, !limitPrefsOff { return lifted }
        if let p = pendingMacOSLimit, canSetMacOSLimit, limitWork.outstanding > 0 || link.macOSLimitPrefs == nil { return p.value }
        // What's in the preferences is the limit that was chosen, also while macOS reports nothing on battery
        // and after a put-back. One set by hand that macOS hasn't taken isn't the limit in force yet.
        if !simulation, canSetMacOSLimit, !limitSetByHandWaits, let chosen = link.macOSLimitPrefs?.limitOn,
           (1...100).contains(chosen) { return chosen }
        // Switched off since macOS last reported it (it says nothing on battery): the preferences know.
        if canSetMacOSLimit, limitPrefsOff, macOSLimitFromEarlierReport { return 100 }
        // While Plateau has the charger off macOS says nothing: a lost reply mustn't bring its earlier report
        // back over the limit the helper named since.
        if chargerHeldOff, macOSLimitFromEarlierReport, !simulation, let chosen = link.macOSLimitPrefs?.limitOn { return chosen }
        if limitHeldByMacOS { return macOSLimit ?? settings.chargeLimit }
        if canSetMacOSLimit {
            // macOS's limit is the only one here. None set means it charges to 100%; an unreadable
            // limit falls back to Plateau's saved one, kept inside what macOS accepts.
            if systemLimit?.reading == SystemChargeLimit.Reading.none { return 100 }
            return LimitInput.snap(Double(settings.chargeLimit), range: LimitInput.macOSRange, step: 1)
        }
        return settings.chargeLimit
    }
    /// Plateau can change macOS's Charge Limit: the policy allows it and the helper is connected. Never
    /// in the simulator.
    var canSetMacOSLimit: Bool {
        if previewProbe != nil { return previewMacOSLimitWritable }
        return !simulation && policy.macOSChargeLimit && helper == .connected
    }
    /// Plateau changed macOS's limit for Top up, calibration or a pause and can't put it back right now.
    var macOSLimitPutBackWaiting: Int? {
        guard !simulation, previewProbe == nil, let back = controller.macOSLimitLiftedFrom, !canSetMacOSLimit else { return nil }
        return back
    }
    /// The helper has changed macOS's Charge Limit and not put it back.
    var macOSLimitChangedByPlateau: Bool { previewProbe != nil ? previewMacOSLimitWritable : link.macOSLimitChanged }
    /// Not while it's changed for a pause, Top up or calibration: ending that puts the limit back.
    var canUndoLimitChange: Bool { macOSLimitChangedByPlateau && controller.macOSLimitLiftedFrom == nil }
    /// A limit sent to macOS and not yet seen in `battlimit`, with when it was sent.
    var pendingMacOSLimit: (value: Int, sentAt: Date)? {
        get { macOSLimitTracker.pending.map { ($0.value, $0.sentAt) } }
        set { macOSLimitTracker.pending = newValue.map { MacOSLimitTracker.Pending(value: $0.value, sentAt: $0.sentAt) } }
    }
    /// A limit sent mid-charge that macOS hasn't taken yet.
    var macOSLimitAwaitingNextPercent: MacOSLimitTracker.Awaiting? {
        get { macOSLimitTracker.awaiting }
        set { macOSLimitTracker.awaiting = newValue }
    }
    /// macOS charging past its own limit on purpose (a periodic full charge).
    private(set) var macOSFullCharge = MacOSFullChargeWatch()

    /// True when macOS itself is pausing charging at this level, so Plateau doesn't need to. A limit set over
    /// none counts before macOS reports it: that can take until the next percent, and on battery the next plug-in.
    func macOSPausesCharging(at percent: Int) -> Bool {
        if limitHold != nil { return macOSHoldsPause }
        let limitIsSet = limitHeldByMacOS || (canSetMacOSLimit && link.macOSLimitPrefs?.limitOn != nil)
        return limitIsSet && percent >= limitInForce
    }
    /// The conversation with the helper: what was sent, what it confirmed, its policy.
    var link = HelperLink()
    var helper: HelperConnection { link.connection }
    /// Connected, or in error: a reply that timed out doesn't mean the helper isn't there, so a hand-back
    /// still goes. Not when it's missing, nor when it speaks another version (the link sends that one its
    /// reset).
    var helperMayBeListening: Bool {
        switch helper {
        case .connected, .error: return true
        case .notInstalled, .incompatible: return false
        }
    }
    var policy: WritePolicy { link.policy }
    var policyNote: String { link.policyNote }
    /// The result of the last action that didn't go as asked, shown in the popover and on every
    /// dashboard page until dismissed or for `actionMessageLifetime`.
    var lastActionMessage: String? {
        didSet {
            guard lastActionMessage != oldValue else { return }
            lastActionMessageAt = lastActionMessage == nil ? nil : currentDate()
            if let m = lastActionMessage { announce(m) }
        }
    }
    private(set) var lastActionMessageAt: Date?
    static let actionMessageLifetime: TimeInterval = 300   // long enough to be seen on coming back to the Mac
    func dismissActionMessage() { lastActionMessage = nil }

    /// The answer to something the user just did. Unlike setting `lastActionMessage`, a repeat of the
    /// same words still counts: its time is renewed and VoiceOver hears it again, so pressing a button
    /// twice never looks like nothing happened. Messages from readings, which repeat on
    /// every tick, set `lastActionMessage` and are announced once.
    func say(_ message: String) {
        if lastActionMessage == message {
            lastActionMessageAt = currentDate()
            actionMessageRepeats += 1
            announce(message)
        } else {
            lastActionMessage = message
        }
    }
    /// Counts repeats, so a view can show that the same answer came again.
    private(set) var actionMessageRepeats = 0

    /// Something appeared on screen in silence; VoiceOver hears it too. Not in tests.
    func announce(_ m: String) {
        guard hooks == nil else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: m, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    /// Power by component through the helper (AppModel+Power.swift).
    var powerBreakdown = PowerBreakdownState()
    /// Why the helper's last reply to an instruction didn't switch the charger off, if it didn't.
    var chargerOffRefusal: String?
    /// The charger is switched off by Plateau right now: confirmed by the helper's applied state (or the
    /// simulator's), not merely requested. While true, macOS may report the charger as unplugged.
    var chargerHeldOff = false
    /// The charger is connected as far as Plateau can tell: macOS says so, or Plateau has it switched off
    /// (when macOS may call it unplugged).
    var effectivelyPluggedIn: Bool { (snapshot?.isPluggedIn ?? false) || chargerHeldOff || chargerReleasedSinceReading }
    /// The helper confirmed the charger back on since the last reading, which was taken with it off
    /// ("unplugged"): until the next reading it still counts as plugged in, so a Stop doesn't show
    /// "On battery" and refuse Top up for a reading's time.
    private var chargerReleasedSinceReading = false
    /// Keep the Mac awake for a while. Not saved: a hold never outlives this session.
    var sleepControl = SleepControl() { didSet { if sleepControl != oldValue { updateSleepControlAssertion() } } }
    /// True when keep-awake really holds a power assertion (normal mode only; pretend in simulation-only mode).
    var sleepControlIsReal: Bool { launchMode == .normal }

    var settings = ChargeSettings() { didSet { if settings != oldValue { save(); scheduleReevaluate() } } }
    /// The real battery's settings while the simulator is on, where changes are for the pretend one: these are
    /// saved, and come back on leaving it.
    @ObservationIgnored private(set) var realSettings: ChargeSettings?
    /// While simulating: when the real battery's last calibration finished. Saved in place of a pretend one.
    @ObservationIgnored private(set) var realCalibrationCompleted: Date?
    @ObservationIgnored private var fellAsleepAt: Date?
    var catchUpMissed = false { didSet { save() } }
    var lowPowerRules = LowPowerRules() { didSet { if lowPowerRules != oldValue { save() } } }
    /// High Power Mode rules (AppModel+EnergyMode.swift). Saved only when changed from the defaults.
    var energyModeRules = EnergyModeRules() { didSet { if energyModeRules != oldValue { save() } } }
    var energyModeEngine = EnergyModeRuleEngine()
    /// Plateau set the charger's Energy Mode to High and hasn't put it back (saved: a relaunch while warm
    /// must still put it back). See AppModel+EnergyMode.swift.
    var energyModeSetHigh = false { didSet { if energyModeSetHigh != oldValue { save() } } }
    /// A change the rules want that the helper hasn't confirmed yet, and when it was last sent.
    var energyModePending: EnergyModeChange?
    var energyModeLastAttempt = Date.distantPast
    /// The low-battery rule's Low Power was sent and nobody has chosen another mode there since.
    @ObservationIgnored var lowRuleSent = false
    /// The low-battery rule turned the battery's Low Power on and it hasn't been put back: what the battery
    /// had before (saved: a relaunch, or the Mac restarting, mustn't leave it for the next unplug). Nil
    /// otherwise. See `stepLowPowerRules` in AppModel+EnergyMode.swift.
    var lowRuleBatteryBefore: EnergyMode? {
        didSet {
            guard lowRuleBatteryBefore != oldValue else { return }
            if lowRuleBatteryBefore == nil { lowRulePutBackGaveUpAt = nil }
            save()
        }
    }
    /// Since when putting it back has been wanted (nil: not wanted), and when it was last given up after
    /// five failed tries (it's then tried every five minutes).
    var lowRulePutBackSince: Date?
    var lowRulePutBackGaveUpAt: Date?
    /// Low Power rule changes the helper hasn't confirmed yet (AppModel+EnergyMode.swift), and when they
    /// were last sent.
    var lowPowerPending: [LowPowerWaiting] = []
    var lowPowerLastAttempt = Date.distantPast
    /// The last change the helper confirmed, and when: shown so a rule's action can be seen.
    var energyModeLastSwitched: EnergyModeChange?
    /// Failed tries in a row; at `energyModeMaxTries` Plateau stops until the situation changes.
    var energyModeFailures = 0
    var energyModeLastSwitchedAt: Date?
    /// macOS's Energy Mode per source as last read (`pmset -g custom`, once a minute); nil before a read.
    var energyModeReading: EnergyModeReading? {
        didSet { if let r = energyModeReading, r.namesAMode { hasNoHighPower = r.onlyLowPower } }
    }
    /// macOS reports no High Power here (`EnergyModeReading.onlyLowPower`): only Low Power on or off. From the
    /// last reading that named a mode, so one that fails doesn't bring High Power back for a minute.
    private(set) var hasNoHighPower = false
    var lastEnergyModeRead = Date.distantPast
    /// When the read behind `energyModeReading` started (nil: none yet), and when Plateau last had an Energy
    /// Mode change confirmed: a reading started before that change doesn't say what macOS holds now.
    var energyModeReadingStartedAt: Date?
    var energyModeChangedAt = Date.distantPast
    /// Since when putting back Plateau's High has been wanted: it waits for a reading started since then
    /// (nil: not wanted).
    var energyModePutBackSince: Date?
    var energyModeReadInFlight = false
    var notificationSettings = NotificationSettings() { didSet { if notificationSettings != oldValue { save() } } }
    /// Low Power Mode can actually be switched: in the simulator, or through the helper with the policy allowing it.
    /// Low Power Mode is Energy Mode's Low Power (`powermode 1`): it switches with Energy Mode's check.
    var canSwitchLowPowerMode: Bool { simulation || canSwitchEnergyMode }
    var updateInterval: Double = 5 { didSet { save(); restartTimer() } }
    var menuBarStyle: MenuBarStyle = .iconAndPercent { didSet { if menuBarStyle != oldValue { save() } } }
    /// Which popover sections show, in what order. The banner, notices and readout always show.
    var popoverLayout = PopoverLayout() { didSet { if popoverLayout != oldValue { save() } } }
    /// Energy use per app: the real one reads `top`; the simulator's is pretend; tests use their hook.
    @ObservationIgnored private lazy var realEnergy: EnergyMonitor = {
        if let hooks { return EnergyMonitor(read: hooks.readEnergy ?? { .rows([]) }, nameFor: { ($0.command, false) }) }
        return EnergyMonitor()
    }()
    @ObservationIgnored private lazy var simulatedEnergy = EnergyMonitor.simulated()
    var energy: EnergyMonitor { simulation || launchMode == .simulationOnly ? simulatedEnergy : realEnergy }

    /// Use the synthetic battery instead of the real one (always on in simulation-only mode).
    var simulation = false {
        didSet {
            guard simulation != oldValue else { return }
            // Nothing started on one side carries over to the other: a discharge, Top up or
            // calibration started in the simulator must never run on the real Mac (and a real one
            // isn't continued on the synthetic battery). Not while loading: a relaunch keeps what was running.
            lastNotificationState = nil   // the other side's state is not a transition to post
            chargerReleasedSinceReading = false   // a Stop on one side says nothing about the other's charger
            weakCharger = WeakChargerWatch()   // nor is the other side's charger
            // Its switches are pretend too: Automatic discharge tried there must not run the real battery down.
            if launchMode == .normal {
                if simulation {
                    realCalibrationCompleted = controller.lastCalibrationCompleted
                    realSettings = settings
                } else if let real = realSettings {
                    realSettings = nil
                    settings = real
                    controller.lastCalibrationCompleted = realCalibrationCompleted
                }
            }
            if !isLoading {
                controller.stopDischarge()
                controller.stopTopUp()
                controller.stopCalibration()
                controller.endHolds(now: currentDate())
                controller.heat.phase = .idle   // one battery's heat is not the other's
            }
            // A limit changed for what just stopped goes back now: nothing would put it back in the simulator.
            if simulation && !isLoading && launchMode == .normal && helperMayBeListening { settleMacOSLimitNow() }
            save()
            // Leaving real control: hand the hardware straight back to macOS instead of waiting for the watchdog.
            // Entering the simulator: the real battery's read failures aren't the pretend battery's.
            if simulation { batteryReadFailing = false; readingLost = false; handBackOwed = false }
            if simulation && launchMode == .normal && helperMayBeListening {
                link.handBack()
                helperSend(HelperRequest(command: .reset)) { _ in }
            }
            // Leaving the simulator: its reading and what it asked for are not the real battery's.
            // The next real reading decides; if there isn't one, the battery shows as unreadable.
            if !simulation && !isLoading {
                snapshot = nil
                requested = .passthrough
                chargerHeldOff = false
                chargerReleasedSinceReading = false
                // Its limit may have been changed in System Settings meanwhile: the helper's next reply says.
                limitWork.prefsNeededPast = link.macOSLimitPrefsCount
            }
            if !isLoading { tick() }
        }
    }
    var simSpeed: Double = 60 { didSet { save() } }
    var sim = SimulatedBattery(charge: 64, pluggedIn: true)

    let launchMode: LaunchMode
    var hardwareAvailable: Bool { launchMode == .normal }

    // MARK: Private
    private var smc: SMC?
    private var reader: BatteryReader?
    private var timer: Timer?
    private var pendingReevaluate: DispatchWorkItem?
    private var sleepAssertion: IOPMAssertionID = 0
    /// The Low Power rules' memory: one for the real battery, one for the simulator's. A pretend unplug or
    /// low battery is never a change of the real Mac's situation, nor the other way round.
    private var realLowPowerEngine = LowPowerRuleEngine()
    private var simLowPowerEngine = LowPowerRuleEngine()
    private var lowPowerEngine: LowPowerRuleEngine {
        get { simulation ? simLowPowerEngine : realLowPowerEngine }
        set { if simulation { simLowPowerEngine = newValue } else { realLowPowerEngine = newValue } }
    }
    private var sleepControlAssertion: IOPMAssertionID = 0
    private var sleepControlAssertionKind: SleepControl.Assertion = .none
    private var lastHelperCheck = Date.distantPast
    /// The helper's setup checks as it last reported them (nil: none reported; see AppModel+Setup.swift).
    var setup: SetupStatus?
    var lastSetupPoll = Date.distantPast
    var setupScheduler = SetupScheduler()
    var lastSystemLimitRead = Date.distantPast
    /// What's under way with macOS's limit (AppModel+MacOSLimit.swift).
    var limitWork = LimitWork()
    private var settingBeforeMacOSLimitSends = ChargeSettings().chargeLimit
    /// Links not followed yet, and until when they may wait (nil: not started). See `openLink`.
    @ObservationIgnored var waitingLinks: [URL] = []
    @ObservationIgnored var linksWaitUntil: Date?
    /// Answers a link's question in tests; nil in the app, which shows an alert.
    var confirmLink: ((String) -> Bool)?
    /// Answers "Start calibration?" in tests and screenshots; nil in the app, which asks with an alert.
    var confirmCalibration: (() -> Bool)?
    /// Tells the schedule what came of the pause it started, once that's known.
    var pauseSettle: ((String) -> Void)?
    private var systemLimitReadInFlight = false
    var lastPersist = Date()
    /// Samples recorded since `history.json` was last written; they're saved in a small file beside it.
    var unsavedHistory: [HistorySample] = []
    /// `history.json` was read or written by this launch, so the small file is enough for now.
    var historyFileIsSound = false
    /// True while the saved state is being read: what it sets isn't saved again.
    var isLoading = false
    /// When the battery was last read; a reading older than `staleReadingGrace` isn't shown.
    private var lastGoodRead: Date?
    static let staleReadingGrace: TimeInterval = 15
    let defaults: StateStore?
    private let helperQueue = DispatchQueue(label: "com.plateau.app.helper")
    let hooks: AppHooks?   // internal: the model's extensions read through it too
    /// Nil while rendering screenshots and in tests that don't supply one: nothing is posted then.
    let notifier: NotificationPort?
    var notificationPlanner = NotificationPlanner()
    private var lastNotificationState: NotificationState?
    /// The helper answered at least once since launch; only then can contact be "lost".
    private var helperWasConnected = false
    private var helperUnreachableSince: Date?
    /// The Helper section's action waiting for the password or running as root (set only by
    /// `performHelperAction`), and what the last one came to.
    var helperActionRunning: HelperAction?
    var helperActionResult: HelperActionResult?
    /// The first-launch offer to install the helper (see AppModel+HelperPrompt.swift): showing now,
    /// and whether it's been answered or made moot by a helper already being there. Saved: it's offered once.
    var helperPromptShowing = false
    var helperPromptAnswered = false
    @ObservationIgnored private var adminRunnerCache: AdminRunner??
    /// Runs root actions through macOS's password prompt: the real one only in the real app.
    var adminRunner: AdminRunner? {
        if let cached = adminRunnerCache { return cached }
        let made: AdminRunner? = hooks.map { $0.adminRunner } ?? (launchMode == .normal
            ? OsascriptAdminRunner(helperFolder: Bundle.main.resourceURL?.appendingPathComponent("Helper"),
                                   compiledSHA256: BuildInfo.helperSHA256)
            : nil)
        adminRunnerCache = .some(made)
        return made
    }
    /// Forgets that the helper ever answered, after it was removed on purpose: only a helper that
    /// answers again can be "lost" later.
    func forgetHelperContact() {
        helperWasConnected = false
        helperUnreachableSince = nil
    }
    /// Whether the helper is installed, whether or not it's answering.
    func helperFilesInstalled() -> Bool {
        hooks.map { $0.helperFilesInstalled?() ?? false }
            ?? Self.helperFilesInstalled(exists: FileManager.default.fileExists(atPath:))
    }
    /// Both files. With only the launchd file left (a cleaner took the program) there's nothing to start,
    /// and the uninstall script refuses without it: installing again is what works.
    nonisolated static func helperFilesInstalled(exists: (String) -> Bool) -> Bool {
        exists(HelperIPC.launchDaemonPlist) && exists(HelperIPC.installedBinary)
    }

    /// Where saved state lives. Tests pass a temporary suite and folder, never the real ones.
    struct Storage {
        var defaults: StateStore
        var historyDirectory: URL
    }
    let storageOverride: Storage?

    /// `hooks` and `storage` are for tests only: they replace IOKit, the helper socket, the clock, and
    /// where settings and history are saved.
    init(launchMode: LaunchMode, persist: Bool = true, hooks: AppHooks? = nil, storage: Storage? = nil) {
        self.launchMode = launchMode
        self.hooks = hooks
        self.storageOverride = storage
        // The real notification centre only in the real app: renders don't persist, tests pass hooks.
        self.notifier = hooks?.notifier ?? ((hooks == nil && storage == nil && persist) ? SystemNotificationPort() : nil)
        if let storage {
            self.defaults = storage.defaults
        } else {
            self.defaults = persist ? (launchMode == .simulationOnly ? UserDefaults(suiteName: "com.plateau.app.simulation") : .standard) : nil
        }
        load()
        if launchMode == .simulationOnly {
            simulation = true
            probe = Self.demoProbe
        }
    }

    /// What the simulation pretends this Mac has, so every screen can be exercised safely.
    static let demoProbe = HardwareProbe(smcAvailable: true, adapterControl: .chie,
                                         temperatureKeys: ["TB0T"], systemPowerKey: "PSTR", adapterPowerKey: "PDTR",
                                         keyReport: ["CHIE": "simulated"])

    /// Renderer-only: show the honest feature matrix for a recorded probe without touching hardware.
    var previewProbe: HardwareProbe?

    var features: [FeatureStatus] { withSetupWords(matrixFeatures) }

    private var matrixFeatures: [FeatureStatus] {
        if let previewProbe {
            return FeatureMatrix.evaluate(probe: previewProbe, helperConnected: previewMacOSLimitWritable,
                                          policy: previewMacOSLimitWritable ? WritePolicy(macOSChargeLimit: true) : .disabled,
                                          macOSLimit: previewMacOSLimit)
        }
        if simulation {
            return FeatureMatrix.evaluate(probe: Self.demoProbe, helperConnected: true,
                                          policy: WritePolicy(adapterControl: true, macOSChargeLimit: true, powerMode: true), simulated: true)
        }
        return FeatureMatrix.evaluate(probe: probe, helperConnected: helper == .connected, policy: policy, macOSLimit: macOSLimit,
                                      noHighPower: hasNoHighPower)
    }

    func feature(_ id: FeatureID) -> FeatureStatus? { features.first { $0.id == id } }

    /// True when the UI should reflect this Mac's real capabilities (normal mode, or the renderer's preview).
    var realCapabilities: Bool { !simulation || previewProbe != nil }

    /// Whether a control for this feature can do anything right now.
    func canUse(_ id: FeatureID) -> Bool { Self.canUse(id, in: features, realCapabilities: realCapabilities) }

    /// The simulator pretends everything works. Otherwise a feature can be used only when its row says
    /// it works (exactly or approximately); a feature with no row can't be.
    static func canUse(_ id: FeatureID, in features: [FeatureStatus], realCapabilities: Bool) -> Bool {
        guard realCapabilities else { return true }
        return features.first { $0.id == id }?.state.canAct ?? false
    }

    var isEnforced: Bool {
        let chargerOffWorks = canUse(.discharge)
        if !requested.adapterEnabled && !chargerOffWorks { return false }
        // The charger counts as off only once the helper (or the simulator) confirms it: a refusal, a write
        // that failed or another user's control all leave it on, and "Discharging" must not show beside a
        // charger that's still charging.
        if !requested.adapterEnabled && !chargerHeldOff { return false }
        // With the charger switched off nothing can charge, so a pause that can't be made isn't missed.
        // Plateau has no pause of its own (only the simulator holds its pretend battery at the limit): it
        // counts while macOS holds the battery at its limit, or a pause's limit is on its way.
        let chargerHeldOffByRequest = !requested.adapterEnabled && chargerOffWorks
        if !requested.allowCharging && !chargerHeldOffByRequest && realCapabilities
            && !macOSPausesCharging(at: snapshot?.percent ?? 0) && !pauseOnItsWay { return false }
        return true
    }

    // MARK: Lifecycle

    func start() {
        if launchMode == .normal {
            if let hooks {
                probe = hooks.probe
            } else {
                smc = try? SMC()
                probe = HardwareProber.probe(smc: smc)   // read-only
                reader = BatteryReader(smc: smc, probe: probe)
                observeSleep()
            }
            refreshHelper(force: true)
            offerHelperOnFirstLaunch()
        }
        refreshLoginItem()
        tick()
        restartTimer()
        linksWaitUntil = currentDate().addingTimeInterval(Self.linkWait)
        followWaitingLinks()
    }

    private func restartTimer() {
        timer?.invalidate()
        guard hooks == nil, !isLoading else { return }   // tests drive tick() themselves; `start` sets it after loading
        guard launchMode == .normal || simulation else { return }
        let t = Timer(timeInterval: updateInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = updateInterval / 10   // lets macOS wake once for this and other timers
        // Common modes: the loop (and its heartbeat to the helper) keeps running while a menu or an
        // alert is open. In the default mode alone it would stop, and the helper's watchdog would step in.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func shutdown() {
        controller.endHolds(now: currentDate())   // a pause ends with Plateau: nothing would end it later
        persist()
        sleepControl.stop()   // releases any keep-awake assertion
        guard launchMode == .normal else { return }
        guard helperMayBeListening else { return }
        // A check running now would otherwise go on unseen until the helper misses the app's polls. Not
        // the person's Stop: it runs again the next time Plateau runs. First, since the helper refuses every
        // change while a check runs.
        if setupCheckInProgress(now: currentDate()) {
            _ = helperSendAndWait(HelperRequest(command: .stopCheck, appQuitting: true))
            if controller.macOSLimitLiftedFrom != nil { waitForCheckToEnd() }
        }
        // Quitting while macOS's limit is changed for a while puts it back now, not only at the next launch,
        // which may never come. From the simulator too: a change on record is always a real one.
        // A Top up that had no limit to lift ends too: it would undo the limit set after the next launch.
        if settleMacOSLimitNow() || controller.macOSLimitLiftedFrom == nil { controller.stopTopUp(); persist() }
        _ = helperSendAndWait(HelperRequest(command: .reset))   // the charger always comes back on
    }

    /// The helper answers a stop at once, while the check still puts its own change back: a few seconds at most.
    private func waitForCheckToEnd() {
        for _ in 0..<20 {
            guard case .success(let reply)? = helperSendAndWait(HelperRequest(command: .checkStatus)), reply.setup?.running != nil else { return }
            if hooks == nil { Thread.sleep(forTimeInterval: 0.25) }
        }
    }

    // MARK: Helper I/O (the only places that reach the socket)

    func currentDate() -> Date { hooks?.now() ?? Date() }

    private func helperInstalled() -> Bool { hooks?.helperInstalled() ?? HelperClient.isInstalled() }

    /// Refused outside normal mode: simulation-only never reaches the helper, whatever asks.
    struct NotInNormalMode: Error, CustomStringConvertible { var description: String { "Nothing is sent to the helper in the simulation." } }

    func helperSend(_ request: HelperRequest, _ done: @escaping @MainActor (Result<HelperResponse, Error>) -> Void) {
        guard launchMode == .normal else { done(.failure(NotInNormalMode())); return }
        // A reset asks for the charger on; "may still be off" ends only when one is answered.
        if request.command == .reset { lastSentAsksChargerOn = true }
        else if let s = request.state {
            lastSentAsksChargerOn = s.adapterEnabled
            chargerOffLastSentAt = s.adapterEnabled ? nil : currentDate()
        }
        let done = newestLimitPrefsOnly(done)
        if let hooks { hooks.sendToHelper(request, done); return }
        let callback = MainActorCallback(done)
        helperQueue.async {
            let result = Result { try HelperClient.send(request) }
            DispatchQueue.main.async { MainActor.assumeIsolated { callback.call(result) } }
        }
    }

    /// Sends behind whatever is still queued and waits for the answer (each request takes 2 s at most). Nil:
    /// not in normal mode, or a test's helper that answers later.
    func helperSendAndWait(_ request: HelperRequest) -> Result<HelperResponse, Error>? {
        guard launchMode == .normal else { return nil }
        var answer: Result<HelperResponse, Error>?
        if hooks != nil {
            helperSend(request) { answer = $0 }
        } else {
            newestLimitPrefsOnly { answer = $0 }(helperQueue.sync { Result { try HelperClient.send(request) } })
        }
        return answer
    }

    /// Answers can reach the app out of order (one waited for overtakes those on their way): the limit's
    /// preferences in an answer older than the last one taken in are dropped from it.
    private var requestsSent = 0
    private var newestAnswered = 0
    private func newestLimitPrefsOnly(_ done: @escaping @MainActor (Result<HelperResponse, Error>) -> Void)
        -> @MainActor (Result<HelperResponse, Error>) -> Void {
        requestsSent += 1
        let number = requestsSent
        return { [weak self] result in
            guard let self, case .success(var reply) = result else { done(result); return }
            if number < self.newestAnswered { reply.macOSLimitPrefs = nil } else { self.newestAnswered = number }
            done(.success(reply))
        }
    }

    /// The helper is asked again at the next tick, not at the next heartbeat.
    func askHelperSoon() { lastHelperCheck = .distantPast }

    /// The reset owed to the helper since the battery reading went. Sent at once, then
    /// every `HelperLink.retryInterval` until a reply confirms it, also while the link is in error (a reset
    /// only moves to the defaults and is always allowed). Its reply is taken in, so the link recovers while
    /// the battery is unreadable and the helper's last "charger off" stands until the reset is confirmed.
    private var handBackOwed = false
    private var lastHandBackTry = Date.distantPast
    private func finishHandBack(now: Date) {
        guard handBackOwed, launchMode == .normal, !simulation else { return }
        switch helper { case .connected, .error: break; default: return }
        guard now < lastHandBackTry || now.timeIntervalSince(lastHandBackTry) >= HelperLink.retryInterval else { return }
        lastHandBackTry = now
        helperSend(HelperRequest(command: .reset)) { [weak self] r in
            guard let self else { return }
            if case .success = r {
                self.handBackOwed = false
                self.chargerOffLastSentAt = nil
                self.link.forgetLastSent()   // the next real reading sends its state afresh
            }
            self.absorb(r)
        }
    }

    private func scheduleReevaluate() {
        guard !isLoading else { return }    // `start` ticks; a second copy, which never starts, mustn't
        pendingReevaluate?.cancel()
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.tick(advanceSimulation: false) } }
        pendingReevaluate = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    // MARK: Tick

    func tick(advanceSimulation: Bool = true) {
        let now = currentDate()
        sleepControl.expire(now: now)   // before the battery read, which can return early
        followTimeZone()
        if launchMode == .normal, setupCheckInProgress(now: now),
           abs(now.timeIntervalSince(lastSetupPoll)) >= Self.setupPollWhileChecking { pollSetup() }
        runSetupScheduler(now: now)
        if let at = lastActionMessageAt, now.timeIntervalSince(at) >= Self.actionMessageLifetime || now < at {
            lastActionMessage = nil
        }
        let s: BatterySnapshot
        if simulation {
            if advanceSimulation { sim.advance(seconds: updateInterval * simSpeed) }
            s = sim.snapshot(at: now)
        } else {
            guard let r = hooks?.readBattery(now) ?? reader?.read(now: now) else {
                batteryUnreadable(now: now)
                return
            }
            batteryReadFailing = false
            readingLost = false
            handBackOwed = false   // the normal loop takes over
            lastGoodRead = now
            chargerReleasedSinceReading = false
            s = r
        }
        snapshot = s
        // After the battery read: a "no limit" reading means something different on battery.
        if !simulation { refreshSystemLimit(now: now); refreshEnergyModeReading(now: now) }
        chargerHeldOff = simulation ? sim.chargerHeldOff : link.chargerHeldOff(now: now)
        if !effectivelyPluggedIn { limitWork.heatHoldFailed = false; limitWork.heatRefused.clear() }
        if canSwitchLowPowerMode {
            // While the High Power rules act, the charger's Energy Mode is theirs (energyModeRulesActive).
            let before = lowPowerEngine.lastSituation
            let changes = lowPowerEngine.step(lowPowerRules, pluggedIn: effectivelyPluggedIn, percent: s.percent, current: s.lowPowerMode)
                .filter { !(energyModeRulesActive && $0.source == .charger) }
            if !simulation {
                stepLowPowerRules(changes, situation: lowPowerEngine.lastSituation, situationChanged: lowPowerEngine.lastSituation != before)
            } else if !changes.isEmpty {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        // Only on the side it was decided for: the simulator's never reaches the real Mac.
                        guard let self, self.simulation else { return }
                        for c in changes { self.setLowPowerMode(c.on, source: c.source) }
                    }
                }
            }
        }
        stepEnergyModeRules(s)
        var inForce = settings
        // While a pause holds macOS's limit, the limit to compare it with is the one to put back, also while
        // the helper is out of reach for a moment (`limitInForce` then shows the held one).
        // The same for calibration: with the lifted limit, 100% would read as back at the limit and finish it.
        let holding = controller.pausedAt != nil || controller.heatHoldAt != nil || controller.calibration != nil
        inForce.chargeLimit = (holding && !simulation ? controller.macOSLimitLiftedFrom : nil) ?? limitInForce
        // A feature that can't run on this Mac doesn't steer the rules, whatever was saved for it (the
        // switches show it off). Saved settings are left as they are for a Mac or policy where it can.
        if !canUse(.heatProtection) && !heatHoldStands { inForce.heatProtectionEnabled = false }
        // A saved Automatic discharge doesn't steer where it can't run (the switch shows it off).
        if !canUse(.discharge) { inForce.automaticDischarge = false }
        let charging = s.chargingNow
        // A pause's limit that macOS has taken doesn't explain a charge past it.
        let plateauExplains = (limitHold == nil && (controller.topUpActive || controller.calibration != nil))
            || (controller.macOSLimitLiftedFrom != nil && !holdTaken) || pendingMacOSLimit != nil
            || macOSLimitAwaitingNextPercent != nil || chargerHeldOff
        macOSFullCharge.update(macOSLimit: limitHeldByMacOS ? macOSLimit : nil, percent: s.percent,
                               pluggedIn: s.isPluggedIn, charging: charging, plateauExplains: plateauExplains, now: now)
        let heldForHeat = controller.heatHoldAt != nil
        let out = controller.step(s, settings: inForce, now: now, chargerHeldOff: chargerHeldOff,
                                  macOSChargingToFull: macOSFullCharge.chargingPastLimit && charging,
                                  canHoldLimit: heatMayHoldLimit, canSwitchCharger: canUse(.discharge))
        requested = out
        // macOS charged past the heat pause's limit, so the charger switch took over: it keeps the job.
        if heldForHeat && out.mode == .heatPaused && out.limitHold == nil { limitWork.heatHoldFailed = true }
        manageMacOSLimitLift()
        settlePause()

        if simulation {
            sim.apply(out)
            // The simulator switches the charger at once: show it now, not one reading later.
            chargerHeldOff = sim.chargerHeldOff
            notices = previewProbe.map { explain(out, probe: $0, policy: .disabled, helper: .notInstalled,
                                                 macOSPauses: macOSPausesCharging(at: s.percent)) } ?? []
            if previewProbe == nil, launchMode == .normal, let back = controller.macOSLimitLiftedFrom {
                notices.append("On the real battery, Plateau is still putting macOS's Charge Limit back to \(back)%. You can also set it in System Settings → Battery → Charging.")
            }
        } else {
            enforce(out, now: now)
        }
        updateSleepAssertion(mayKeepAwake)
        // Judged by the charger Plateau has confirmed off, not by what it asked for.
        weakCharger.update(adapterWatts: chargerHeldOff ? nil : s.adapterRatedWatts, systemPowerW: s.systemPowerW, now: now)
        updateNotifications(s, out: out, now: now)
        if powerBreakdown.wanted { requestPowerSample() }
        if history.record(s) {
            if !simulation { unsavedHistory.append(HistorySample(s)) }
            if now.timeIntervalSince(lastPersist) > 300 || now < lastPersist { persist(wholeHistory: false) }
        }
        // The schedule is the real battery's: it waits while simulating (as if the Mac were asleep), so
        // a task never runs against pretend data or changes saved settings from the simulator.
        // And until the helper has answered once (or isn't there): a task due as Plateau opens would be
        // logged as skipped, or as not enforced, in the moment before the first reply.
        // Nor in the first minute without the helper: a lost reply comes again within seconds, and the task
        // is still on time then instead of skipped.
        let helperBack = helperUnreachableSince.map { now.timeIntervalSince($0) >= Self.helperLostAfter || now < $0 } ?? true
        if !simulation, link.known, helperBack { runSchedule(now: now) }
    }

    /// A tick without a reading: what was running is stopped, handed back and said once the last reading is
    /// too old to stand.
    private func batteryUnreadable(now: Date) {
        // A present fault: a solid warning (`warnings`), not a dashed notice.
        notices = []
        batteryReadFailing = true
        // An old reading isn't shown as live for long. Past the grace it's dropped, so the chip,
        // gauge and menu bar stop saying "Discharging" while the helper's watchdog (no heartbeats
        // are sent without a reading) puts the charger back to normal. At least one and a half
        // update intervals, so one failed read at a slow interval doesn't blank it.
        let grace = max(Self.staleReadingGrace, updateInterval * 1.5)
        if let last = lastGoodRead, now.timeIntervalSince(last) >= grace || now < last { snapshot = nil }
        if snapshot == nil && !readingLost {
            // Nothing Plateau asked for stands without a reading, so nothing is shown
            // as running: not the last mode, not a charger held off.
            readingLost = true
            updateSleepAssertion(false)   // nothing to charge towards without a reading
            requested = .passthrough
            chargerHeldOff = false
            chargerReleasedSinceReading = false
            // Hand the hardware back now, as on switching to the simulator, so "stopped" is true at
            // once rather than when the helper's watchdog acts.
            // Owed until a reply confirms it: sent now and every few seconds after.
            handBackOwed = true
            lastHandBackTry = .distantPast
            finishHandBack(now: now)
            // Nor does it come back with the reading, switching the charger off unasked.
            var stopped: [String] = []
            if let t = controller.manualDischargeTarget { stopped.append("the discharge to \(t)%"); controller.stopDischarge() }
            if controller.topUpActive { stopped.append("Top up"); controller.stopTopUp() }
            if controller.calibration != nil { stopped.append("the calibration"); controller.stopCalibration() }
            if controller.pausedAt != nil { stopped.append("the pause in charging") }
            controller.endHolds(now: now)
            lastNotificationState?.dischargeTarget = nil   // stopped, not done, wherever the charge is by then
            if !stopped.isEmpty {
                say("Plateau stopped \(stopped.joined(separator: " and ")): it can't read the battery. Start it again once the battery reads.")
            }
        }
        // A limit changed for the Top up, calibration or pause just stopped is put back now, not when
        // the battery next reads: it would charge to 100%, or not at all, meanwhile.
        if readingLost { finishHandBack(now: now) }
        if readingLost && controller.macOSLimitLiftedFrom != nil { refreshHelper(force: false); manageMacOSLimitLift() }
    }

    // MARK: Notifications

    /// Compares this reading with the last and posts what changed (planner: `Notifications.swift`).
    private func updateNotifications(_ s: BatterySnapshot, out: ControlOutput, now: Date) {
        // The baseline waits for the helper's first answer: compared with the starting "not installed",
        // a helper of another version would be news at every launch.
        guard simulation || link.known else { return }
        let state = NotificationState(
            mode: out.mode, percent: s.percent, chargeLimit: limitInForce,
            dischargeTarget: controller.manualDischargeTarget,
            lastCalibrationCompleted: controller.lastCalibrationCompleted,
            weakCharger: weakCharger.active,
            helperProblem: simulation ? nil : helperProblem(now: now),
            limitEnforced: simulation || macOSPausesCharging(at: s.percent),
            heatPaused: heatPauseSaid(s, out: out),
            hasCharged: out.mode == .charging && (s.chargingNow || lastNotificationState.map { $0.mode == .charging && $0.hasCharged } ?? false),
            topUpReachedFull: controller.topUpActive && (out.mode == .full || lastNotificationState?.topUpReachedFull == true))
        defer { lastNotificationState = state }
        guard let notifier else { return }
        let before = notificationPlanner
        for note in notificationPlanner.plan(previous: lastNotificationState, current: state, settings: notificationSettings,
                                             isSimulation: simulation, now: now) {
            notifier.post(note)
        }
        if notificationPlanner != before { save() }
    }

    /// Heat protection has really stopped the charge, and the battery hasn't cooled since: the charger switch
    /// pauses for minutes at a time, over and over, while it's hot. One already there at the first reading
    /// is on screen, not news, however far along it is.
    private func heatPauseSaid(_ s: BatterySnapshot, out: ControlOutput) -> Bool {
        let paused = out.mode == .heatPaused
        guard let last = lastNotificationState else { return paused }
        if paused && isEnforced && requestedIsTrue && !pauseOnItsWay { return true }
        let warm = s.temperatureC.map { $0 > settings.maxTemperatureC - Self.heatCooledBy } ?? false
        return last.heatPaused == true && (paused || (warm && settings.heatProtectionEnabled && effectivelyPluggedIn))
    }
    /// This far under the threshold the battery counts as cooled, so one hovering there isn't news each time.
    private static let heatCooledBy = 2.0

    /// What is wrong with the helper, as far as a notification goes. Contact counts as lost only after
    /// the helper answered once this session and has then been unreachable for a minute: one dropped
    /// reply, or a helper that was never installed, isn't news.
    func helperProblem(now: Date) -> HelperProblem? {
        // Installing, updating or removing stops the helper on purpose; the minute starts afterwards.
        // A setup check owns the helper for its few minutes: no warning then either.
        if helperActionRunning != nil || setupCheckInProgress(now: now) { helperUnreachableSince = nil; return nil }
        switch helper {
        case .connected:
            helperWasConnected = true
            helperUnreachableSince = nil
            return nil
        case .incompatible:
            helperUnreachableSince = nil
            return .protocolMismatch
        case .error, .notInstalled:
            // The timer can fire after a sleep before macOS says "did wake".
            if controller.sleepPending { helperUnreachableSince = now; return lastNotificationState?.helperProblem }
            let since = helperUnreachableSince ?? now
            helperUnreachableSince = since
            guard helperWasConnected else { return nil }
            return now.timeIntervalSince(since) >= Self.helperLostAfter ? .lostContact : nil
        }
    }
    static let helperLostAfter: TimeInterval = 60

    /// Whether macOS lets Plateau post (nil: not asked yet, or not known).
    private(set) var notificationPermission: Bool?
    /// False while rendering screenshots and in tests without a port.
    var canPostNotifications: Bool { notifier != nil }

    func refreshNotificationPermission() {
        guard notifier is SystemNotificationPort else { return }
        NotificationPermissionRelay.model = self
        SystemNotificationPort.permission { allowed in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { NotificationPermissionRelay.deliver(allowed) }
            }
        }
    }

    /// Hands the permission back to whichever model asked (the app has one), without capturing it
    /// in the notification centre's background callback.
    @MainActor enum NotificationPermissionRelay {
        static weak var model: AppModel?
        static func deliver(_ allowed: Bool?) { model?.notificationPermission = allowed }
    }

    /// Posts a sample, which also makes macOS ask for permission the first time.
    func sendTestNotification() {
        notifier?.post(PlateauNotification(kind: .limitReached, title: "Plateau",
                                           body: "Notifications from Plateau look like this."))
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated { self?.refreshNotificationPermission() }
        }
    }

    /// Re-reads macOS's charge limit at most once a minute. Read-only (`pmset -g battlimit`).
    /// The real read runs off the main thread (pmset can take a moment); tests read synchronously.
    private func refreshSystemLimit(now: Date) {
        // Once a minute normally; every 5 s while a limit Plateau sent is waiting to show up.
        let interval = macOSLimitTracker.readInterval(onCharger: snapshot?.isPluggedIn ?? true)
        guard !systemLimitReadInFlight, now < lastSystemLimitRead || now.timeIntervalSince(lastSystemLimitRead) >= interval else { return }
        lastSystemLimitRead = now
        if let hooks {
            guard let read = hooks.readSystemLimit else { return }
            absorbSystemLimit(read(), now: now)
            return
        }
        systemLimitReadInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let reading = SystemChargeLimitReader.read()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.systemLimitReadInFlight = false
                    self.absorbSystemLimit(reading, now: self.currentDate())
                }
            }
        }
    }

    /// Takes in a reading of macOS's limit (decisions: `MacOSLimitTracker.absorb`).
    func absorbSystemLimit(_ reading: SystemChargeLimit, now: Date) {
        let battery = snapshot.map { MacOSLimitTracker.Battery(percent: $0.percent, pluggedIn: $0.isPluggedIn, charging: $0.isCharging) }
        let waitingFor = macOSLimitTracker.pending?.value ?? macOSLimitTracker.awaiting?.value
        let outcome = macOSLimitTracker.absorb(reading, battery: battery, now: now)
        if outcome.reportChanged { save() }
        // A pause's limit macOS never took ends the pause, which says so itself (`manageMacOSLimitLift`).
        let aPauses = limitHold != nil && waitingFor == limitHold
        if let message = outcome.message {
            limitWork.neverTaken = waitingFor
            if aPauses { limitWork.holdNotTaken = true } else { lastActionMessage = message }
        }
    }

    static func shown(_ limit: Int?) -> String { MacOSLimitTracker.shown(limit) }

    /// Sends the requested state to the helper and explains, in plain words, anything that can't be enforced.
    private func enforce(_ out: ControlOutput, now: Date) {
        notices = explainNow(out)
        sendToHelper(out, now: now)
    }

    static let batteryUnreadableNotice = "Battery status unreadable."
    static let readingLostReason = (full: "Plateau can't read the battery right now", short: "Battery unreadable")

    /// The helper has had `chargerOffNoticeDelay` to confirm the charger back on.
    var chargerReturnOverdue: Bool { replyOverdue(since: chargerOnAskedAt) }
    private var chargerOffOverdue: Bool { replyOverdue(since: chargerOffAskedAt) }

    private func replyOverdue(since asked: Date?) -> Bool {
        guard let asked else { return true }
        let now = currentDate()
        return now < asked || now.timeIntervalSince(asked) >= Self.chargerOffNoticeDelay
    }

    private func explainNow(_ out: ControlOutput) -> [String] {
        explain(out, probe: probe, policy: policy, helper: helper, macOSPauses: macOSPausesCharging(at: snapshot?.percent ?? 0))
    }

    /// A helper reply can confirm (or end) the charger being off between readings: take it in at once, so
    /// a discharge that has started isn't shown as "Not enforced" until the next reading.
    private func absorbHeldOffAfterReply() {
        // Not over "unreadable": that reading's notice stands until a reading succeeds.
        guard !simulation, launchMode == .normal, snapshot != nil, !batteryReadFailing else { return }
        let wasHeldOff = chargerHeldOff
        chargerHeldOff = link.chargerHeldOff(now: currentDate())
        if wasHeldOff && !chargerHeldOff && snapshot?.isPluggedIn == false { chargerReleasedSinceReading = true }
        notices = explainNow(requested)
    }

    /// Plain-words explanation of every part of `out` that this Mac can't carry out.
    func explain(_ out: ControlOutput, probe: HardwareProbe, policy: WritePolicy, helper: HelperConnection,
                 macOSPauses: Bool = false) -> [String] {
        var n: [String] = []
        if macOSFullCharge.active, let limit = macOSLimit {
            n.append(MacOSFullChargeWatch.notice(limit: limit, charging: batteryCharging))
        }
        // Back on the charger, macOS's next report is at most a minute away. Nor when the helper names
        // another limit, chosen since: `limitInForce` goes by that one.
        if macOSLimitFromEarlierReport, snapshot?.isPluggedIn != true, macOSLimitAwaitingNextPercent == nil, !limitSwitchedOff,
           !canSetMacOSLimit || (link.macOSLimitPrefs?.limitOn ?? macOSLimit) == macOSLimit {
            n.append("macOS isn't reporting its Charge Limit on battery right now. Plateau goes by the last limit it reported: \(Self.shown(macOSLimit)).")
        }
        if let a = macOSLimitAwaitingNextPercent, snapshot?.isPluggedIn == false {
            // With the charger held off by Plateau it's connected all the same: nothing to do, so nothing to say.
            if !chargerHeldOff { n.append("macOS isn't reporting its Charge Limit on battery right now. Plateau will check for the \(a.value)% once the charger is connected.") }
        } else if out.limitHold != nil, pauseOnItsWay {
            if !holdTaken { n.append(Self.pauseOnItsWayNotice) }
        } else if let a = macOSLimitAwaitingNextPercent {
            n.append("macOS switches to the \(a.value)% Charge Limit when the battery's percentage next changes: it doesn't change the limit mid-charge. Until then it keeps \(Self.shown(macOSLimit)).")
        }
        if !simulation, case .unknown(let why)? = systemLimit?.reading, why == MacOSLimitTracker.notReportedOnBattery {
            n.append("\(why), so Plateau will read it when you plug in.")
        }
        if let back = macOSLimitPutBackWaiting {
            let why = helper != .connected ? "the helper is connected again"
                : !policy.macOSChargeLimit ? "setting macOS's limit is allowed again" : "it can be changed again"
            let still = macOSLimit.flatMap { $0 == back ? nil : "macOS's Charge Limit is still \($0)%, as Plateau set it for a while." }
                ?? "Plateau changed macOS's Charge Limit for a while."
            n.append("\(still) Plateau will put \(back)% back once \(why), or you can set it in System Settings → Battery → Charging.")
        }
        // On battery nothing is charging, so there's nothing to pause; nor with the charger asked off.
        if !out.allowCharging && out.adapterEnabled && !macOSPauses && effectivelyPluggedIn && out.limitHold == nil {
            if limitHeldByMacOS {
                n.append("Charging goes on to macOS's \(limitInForce)% Charge Limit: on this Mac only that limit stops charging.")
            } else if !nothingHoldsALimit {
                // With macOS's limit off, the limit row says so and how to turn it on.
                n.append("Nothing pauses charging at \(limitInForce)% on this Mac: only macOS's Charge Limit can, in System Settings → Battery → Charging.")
            }
        }
        if !out.adapterEnabled {
            if probe.adapterControl == nil {
                n.append("This Mac has no known switch for the charger, so it can't run from the battery while plugged in.")
            } else if helper != .connected {
                n.append("Discharge needs the helper, which isn't running.")
            } else if !policy.adapterControl {
                n.append("Discharging while plugged in is disabled until it's verified on this Mac.")
            } else if let why = chargerOffRefusal {
                n.append("The helper didn't switch the charger off: \(why). It keeps the charger on and Plateau asks again.")
            } else if !chargerHeldOff && effectivelyPluggedIn && chargerOffOverdue {
                n.append("Plateau asked the helper to switch the charger off, and it hasn't confirmed that it did. Plateau keeps asking.")
            }
        }
        return n
    }

    /// The helper's reason for not switching the charger off, from a reply's `refused` list: the words in
    /// brackets after "disable adapter". Nil if none.
    static func chargerOffRefusal(in refused: [String]) -> String? {
        guard let entry = refused.first(where: { $0.hasPrefix("disable adapter") }) else { return nil }
        if let open = entry.firstIndex(of: "("), let close = entry.lastIndex(of: ")"), open < close {
            return String(entry[entry.index(after: open)..<close])
        }
        return entry
    }

    private func sendToHelper(_ out: ControlOutput, now: Date) {
        let state = AppliedState(adapterEnabled: out.adapterEnabled)
        // While the link is in error, the retry carries this state (HelperLink.pollRequest).
        refreshHelper(force: false, wanted: state)
        // While a setup check runs the helper refuses every change; the checkStatus polls are the heartbeat.
        if setupCheckInProgress(now: now) { return }
        // On change, and at least every 30 s as a heartbeat (the helper restores defaults after 90 s of silence).
        guard let send = link.stateToSend(state, now: now) else { return }
        helperSend(HelperRequest(command: .apply, state: send)) { [weak self] in self?.absorb($0) }
    }

    func absorb(_ result: Result<HelperResponse, Error>) {
        switch result {
        case .success(let r):
            if let error = link.absorb(r, now: currentDate()) { lastActionMessage = error }
            // Only replies to an instruction carry `refused` (empty when nothing was refused).
            if let refused = r.refused { chargerOffRefusal = Self.chargerOffRefusal(in: refused) }
        case .failure(let e):
            absorbFailure(e)
        }
        absorbHeldOffAfterReply()
    }

    private func absorbFailure(_ e: Error) {
        if case .incompatible(let v)? = e as? HelperClient.ClientError {
            let alreadyKnown: Bool
            if case .incompatible = link.connection { alreadyKnown = true } else { alreadyKnown = false }
            link.markIncompatible(v)
            // Its one reset goes at once, not at the next 30 s poll, so quitting soon after launch still
            // releases a pause held for an older app. Once per mismatch.
            if !alreadyKnown && !link.resetSentWhileIncompatible { refreshHelper(force: true) }
            return
        }
        let notInstalled = (e as? HelperClient.ClientError) == .notInstalled
        link.absorbFailure((e as? HelperClient.ClientError)?.description ?? "\(e)", notInstalled: notInstalled)
    }

    /// The periodic check: a status poll, or while the link is in error the `wanted` state itself.
    func refreshHelper(force: Bool, wanted: AppliedState? = nil) {
        guard launchMode == .normal else { return }
        let now = currentDate()
        guard force || link.statusPollDue(lastCheck: lastHelperCheck, now: now) else { return }
        lastHelperCheck = now
        guard helperInstalled() else { link.markNotInstalled(); return }
        helperSend(link.pollRequest(wanted: wanted, now: now)) { [weak self] result in
            self?.absorb(result)
            // The setup status rides on a poll the helper answered: never a second doomed request.
            if case .success(let r) = result, r.ok { self?.pollSetup() }
        }
    }

    // MARK: Sleep

    private func updateSleepAssertion(_ wanted: Bool) {
        guard hooks == nil else { return }   // tests never create real power assertions
        if wanted && sleepAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "Plateau: charging to the limit" as CFString, &sleepAssertion)
        } else if !wanted && sleepAssertion != 0 {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
        }
    }

    /// Holds, swaps or releases the keep-awake power assertion to match `sleepControl`. Normal mode only.
    private func updateSleepControlAssertion() {
        guard hooks == nil else { return }   // tests never create real power assertions
        let wanted = sleepControlIsReal ? sleepControl.assertion : .none
        guard wanted != sleepControlAssertionKind else { return }
        if sleepControlAssertion != 0 {
            IOPMAssertionRelease(sleepControlAssertion)
            sleepControlAssertion = 0
        }
        sleepControlAssertionKind = .none
        let type: String
        switch wanted {
        case .none: return
        case .system: type = kIOPMAssertionTypePreventUserIdleSystemSleep
        case .display: type = kIOPMAssertionTypePreventUserIdleDisplaySleep
        }
        if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                       "Plateau: keep awake" as CFString, &sleepControlAssertion) == kIOReturnSuccess {
            sleepControlAssertionKind = wanted
        } else {
            sleepControlAssertion = 0
            lastActionMessage = "macOS refused the keep-awake request."
        }
    }

    private func observeSleep() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemWillSleep() }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        }
    }

    /// Before sleep. Tick first, while the charger still counts as held off: the rules then pause a
    /// discharge for sleep instead of taking macOS's "unplugged" as a real unplug and cancelling it.
    /// Only then forget the confirmation (the helper switches the charger on before the Mac sleeps).
    func systemWillSleep() {
        controller.sleepPending = true
        fellAsleepAt = currentDate()
        link.forgetLastSent()
        tick(advanceSimulation: false)
        // A heat pause has just ended for the sleep: its limit goes back before the Mac sleeps, not at the
        // next reading, to yours or to the 100% of a Top up or calibration. (A pause the user asked for stays.)
        // Without a battery reading the tick couldn't end it.
        if controller.heatHoldAt != nil {
            controller.endHolds(now: currentDate())
            requested.limitHold = nil
        }
        if helperMayBeListening { settleMacOSLimitNow(wanted: temporaryLimitWanted) }
        link.willSleep()
    }

    /// After wake: assume nothing about the charger; the helper's next reply says what it holds.
    func systemDidWake() {
        controller.sleepPending = false
        if let at = fellAsleepAt { controller.calibration?.resume(after: at); fellAsleepAt = nil }
        helperUnreachableSince = nil    // hours asleep aren't time without the helper
        link.didWake()
        tick(advanceSimulation: false)
    }

    // MARK: Commands

    func setLimit(_ v: Int) {
        if canSetMacOSLimit { setMacOSLimit(v); return }
        if !limitHeldByMacOS { settings.chargeLimit = v }
    }

    /// Asks the helper to set macOS's Charge Limit (clamped to `LimitInput.macOSRange`). Shown as pending until
    /// `battlimit` reports it; Plateau's own setting follows so the two agree.
    /// `completion` gets the helper's answer (or `.done` at once when nothing needs sending).
    func setMacOSLimit(_ v: Int, completion: ((MacOSLimitSend) -> Void)? = nil) {
        guard canSetMacOSLimit else { completion?(.refused("Plateau can't set macOS's Charge Limit right now")); return }
        // Steps of 5, as the gauge, the stepper and System Settings offer: a link's 83 is never
        // written. Only a pause uses values in between.
        let value = LimitInput.snap(Double(v), range: LimitInput.macOSRange, step: LimitInput.step(macOSLimit: true))
        // Measured against the limit chosen last, not the one still in force: mid-charge macOS keeps the old one
        // for minutes, and choosing that one again is a real change. One macOS never took is sent again.
        // Nor is one chosen again after it was switched off elsewhere already there, whatever macOS still reports,
        // nor one the helper named before the simulator.
        let switchesOn = limitPrefsOff && limitWork.outstanding == 0 && value < 100
        guard value != limitChosen || limitWork.neverTaken == value || switchesOn || limitPrefsOutdated else { completion?(.done); return }
        if controller.macOSLimitLiftedFrom != nil {
            if !limitPrefsOff {
                // Changed for Top up, calibration or a pause: the new limit is the one to put back afterwards.
                controller.macOSLimitLiftedFrom = value
                settings.chargeLimit = value
                limitWork.chosenMeanwhile = (value, link.macOSLimitPrefsCount, currentDate())
                askHelperSoon()
                completion?(.done)
                return
            }
            controller.clearRecord()        // the limit is off: this choice switches it on, with nothing to put back
        }
        // Sends can overlap (arrow keys on the slider): only the latest one's outcome is acted on, or an
        // older failure arriving late would undo the newer value. If it fails, the setting goes back to what
        // it was before this run of sends.
        if limitWork.outstanding == 0 { settingBeforeMacOSLimitSends = settings.chargeLimit }
        settings.chargeLimit = value
        requestLimit(value, over: nil) { [weak self] outcome, superseded in
            if let self, !superseded {
                switch outcome {
                case .done, .changedElsewhere: break
                case .refused(let why):
                    // The change didn't happen. In the simulator by now? The real setting is the one to put back.
                    if self.realSettings != nil {
                        self.realSettings?.chargeLimit = self.settingBeforeMacOSLimitSends
                    } else {
                        self.settings.chargeLimit = self.settingBeforeMacOSLimitSends
                    }
                    self.lastActionMessage = "macOS's Charge Limit wasn't changed: \(why)"
                case .noAnswer:
                    self.lastActionMessage = "The helper didn't answer in time, so macOS's Charge Limit may not be \(value)% yet."
                }
            }
            completion?(outcome)
        }
    }

    /// Asks the helper to put macOS's Charge Limit back as it was before Plateau first changed it.
    func restoreMacOSLimit() {
        guard !simulation, helper == .connected else { return }
        pendingMacOSLimit = nil
        macOSLimitAwaitingNextPercent = nil
        helperSend(HelperRequest(command: .restoreMacOSLimit)) { [weak self] r in
            guard let self else { return }
            if case .success(let resp) = r, let error = self.link.absorb(resp, now: self.currentDate()) {
                self.lastActionMessage = error
            } else if case .failure(let e) = r {
                self.lastActionMessage = "\(e)"
            } else {
                self.lastActionMessage = "macOS's Charge Limit is back as it was before Plateau changed it."
            }
            self.lastSystemLimitRead = .distantPast
            self.tick(advanceSimulation: false)
        }
    }

    /// The safety guide: the project's docs/SAFETY.md when Plateau runs from the folder it was built in
    /// (build/Plateau.app, the freshest copy), else the copy inside the app, so an installed Plateau can
    /// open it too. Nil only if neither is there; the page then names the file.
    var safetyGuideURL: URL? {
        let project = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/SAFETY.md")
        if FileManager.default.fileExists(atPath: project.path) { return project }
        return Bundle.main.url(forResource: "SAFETY", withExtension: "md")
    }

    /// Opens System Settings → Notifications, where Plateau's notifications are allowed. Changes nothing itself.
    func openNotificationSettings() {
        guard hooks == nil, let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Why a kind of notification can't come on this Mac as things stand (nil: it can). Its switch is
    /// kept, so it applies once the feature is available.
    func notificationUnavailable(_ kind: NotificationKind) -> String? {
        let feature: FeatureID
        switch kind {
        case .topUpDone: feature = .topUp
        case .dischargeDone: feature = .discharge
        case .calibrationDone: feature = .calibration
        case .limitReached, .tooWarm, .weakCharger, .helperProblem, .featureChecks: return nil
        }
        if simulation || canUse(feature) { return nil }
        return "Can't happen on this Mac as things stand: \(unavailableReason(feature).short.lowercasedFirst)."
    }

    /// Opens System Settings → Battery, where macOS's Charge Limit is changed. Changes nothing itself.
    func openBatterySettings() {
        guard hooks == nil, let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Why a discharge to `target` can't start now, whoever asks: the popover, the menu, a link, the
    /// schedule or Charge Control. The one place this is decided; callers only word it.
    func dischargeRefusal(to target: Int) -> String? {
        dischargeBlocker(to: target)?.full ?? (snapshot == nil ? "There's no battery reading yet" : nil)
    }

    /// Starts a discharge, or returns why it didn't.
    @discardableResult
    func startDischarge(to target: Int) -> String? {
        if let why = dischargeRefusal(to: target) { return why }
        guard let s = snapshot else { return "There's no battery reading yet" }
        do {
            try controller.startDischarge(to: target, current: s)
            lastActionMessage = nil
        } catch {
            lastActionMessage = "\(error)"
            return "\(error)".withoutFullStop       // the caller ends the sentence
        }
        tick(advanceSimulation: false)
        return nil
    }

    func stopDischarge() {
        // An automatic discharge has no target to clear; stopping it switches the setting off.
        if controller.manualDischargeTarget == nil && automaticDischargeRunning {
            settings.automaticDischarge = false
            lastActionMessage = "Automatic discharge is off now. Switch it on again in Charge Control."
        }
        controller.stopDischarge()
        tick(advanceSimulation: false)
    }
    /// Plateau is discharging because of the automatic-discharge setting (not a manual discharge).
    /// Only where a discharge can actually run: a saved switch with no helper isn't a running discharge,
    /// and mustn't offer a solid "Stop discharge".
    var automaticDischargeRunning: Bool {
        settings.automaticDischarge && controller.manualDischargeTarget == nil && requested.mode == .discharging
            && dischargeUnavailable == nil
    }
    /// Starts Top up, or returns why it didn't. Already on: nothing to do.
    @discardableResult
    func startTopUp() -> String? {
        guard !controller.topUpActive else { return nil }
        if let why = topUpBlocker?.full { return why }
        limitWork.retry.clear()     // asked for now: an earlier refusal doesn't hold it up
        controller.startTopUp()
        tick(advanceSimulation: false)
        return nil
    }
    func stopTopUp() { controller.stopTopUp(); tick(advanceSimulation: false) }
    /// A button that starts or stops Top up; a refusal is said where the result shows.
    func toggleTopUp() {
        if controller.topUpActive { stopTopUp(); return }
        if let why = startTopUp() { say("Top up didn't start: \(why.lowercasedFirst).") }
    }
    /// Why calibration can't start right now: a full sentence and a caption short enough for a tile.
    var calibrationBlocker: (full: String, short: String)? {
        if readingLost { return Self.readingLostReason }
        // Before macOS's limit: where it can't run at all, turning that limit off wouldn't help.
        if !canUse(.calibration) { return unavailableReason(.calibration) }
        if limitHeldByMacOS && !canSetMacOSLimit {
            return ("macOS's \(limitInForce)% Charge Limit would stop the charge to 100%. Turn it off in System Settings → Battery → Charging first", "macOS's limit is on")
        }
        return helperBusy
    }

    // MARK: Opening at login

    /// macOS's login items in the app; never in simulation-only mode, which must not change anything real.
    @ObservationIgnored private var loginItemCache: LoginItemControl??
    private var loginItem: LoginItemControl? {
        if let cached = loginItemCache { return cached }
        let made: LoginItemControl? = hooks.map { $0.loginItem } ?? (launchMode == .normal ? SystemLoginItem() : nil)
        loginItemCache = .some(made)
        return made
    }
    /// Read on start, after each change and when Settings opens (changes made in System Settings show then).
    private(set) var loginItemState: LoginItemState = .off

    func refreshLoginItem() {
        loginItemState = loginItem?.state ?? .unavailable("Off in the simulation, because it would change a real setting.")
    }

    /// Only ever called from the switch in Settings: it changes the user's login items.
    func setOpenAtLogin(_ on: Bool) {
        guard let loginItem else { refreshLoginItem(); return }
        do {
            if on { try loginItem.register() } else { try loginItem.unregister() }
        } catch {
            lastActionMessage = "Couldn't \(on ? "add Plateau to" : "remove Plateau from") your login items: \(error.localizedDescription)"
        }
        refreshLoginItem()
    }

    /// Running from a build folder: the login item would point there, so it stops working once the
    /// build moves or is deleted. Suggests moving Plateau to Applications first.
    var runsFromBuildFolder: Bool {
        if hooks != nil { return false }
        let path = Bundle.main.bundlePath
        return !path.hasPrefix("/Applications/") && !path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    // MARK: Synthetic data (simulation-only rendering and demos)

    /// Fills history by running the simulator through the past `hours`.
    func seedSyntheticHistory(hours: Double, now: Date = Date()) {
        var b = SimulatedBattery(charge: 92, pluggedIn: false)
        var c = ChargeController()
        var h = BatteryHistory()
        var t = now.addingTimeInterval(-hours * 3600)
        var minute = 0
        while t <= now {
            // Unplugged for the first 3 h of each 8 h block, plugged in otherwise.
            b.pluggedIn = (minute / 60) % 8 >= 3
            b.systemLoadW = 6 + 6 * abs(sin(Double(minute) / 47))
            let s = b.snapshot(at: t)
            b.apply(c.step(s, settings: settings, now: t, chargerHeldOff: b.chargerHeldOff))
            h.record(s)
            b.advance(seconds: 60)
            t += 60
            minute += 1
        }
        history = h
        sim = b
    }
}

/// Carries a main-actor callback through the helper queue. Sendable by hand: it is only ever called
/// on the main actor, after the hop back.
private struct MainActorCallback: @unchecked Sendable {
    let call: @MainActor (Result<HelperResponse, Error>) -> Void
    init(_ call: @escaping @MainActor (Result<HelperResponse, Error>) -> Void) { self.call = call }
}

extension String {
    /// The string with its first letter in lower case, to follow a colon mid-sentence.
    /// Names keep their capital ("Plateau can't…").
    var lowercasedFirst: String {
        ["Plateau", "macOS"].contains { hasPrefix($0) } ? self : prefix(1).lowercased() + dropFirst()
    }

    /// A helper's error put inside a longer sentence, which ends with its own full stop.
    var withoutFullStop: String { hasSuffix(".") ? String(dropLast()) : self }
}
