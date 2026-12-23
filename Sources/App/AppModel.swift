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
    /// `chargerOffNoticeDelay` for the helper's reply, so an ordinary wait doesn't flash it (UI r4 m4).
    private(set) var chargerOffAskedAt: Date?
    static let chargerOffNoticeDelay: TimeInterval = 2
    /// When Plateau last asked for the charger back on; "asked back on" waits as long, so an ordinary
    /// Stop doesn't flash it before the reply (UI r6 minor 7).
    private(set) var chargerOnAskedAt: Date?
    /// The last state actually sent to the helper asked for the charger on (a reset counts). A status
    /// poll sends no state, so on a build whose link-error retry is a poll, nothing new has been asked
    /// (code r6 MAJOR 3).
    private(set) var lastSentAsksChargerOn = true
    /// When a request asking for the charger off last went out (nil once one asks for it on).
    private(set) var chargerOffLastSentAt: Date?
    /// How long after the last request the helper's watchdog may still hold the charger off: its 90 s
    /// of silence plus its 15 s tick.
    static let helperWatchdogCap: TimeInterval = 90 + 15

    /// The helper's confirmation has lapsed (counted from the last reply heard), but the helper counts from
    /// the last request it received and may still hold the charger off: the last request asked for it off,
    /// nothing has asked for it on since, the reading shows no outside power, and the watchdog can't have
    /// acted yet. Shown as switched off, not as unplugged (code r7 UI, seen outside the diff). Display only.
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
    private(set) var realHistory = BatteryHistory()
    private var simHistory = BatteryHistory()
    /// The history of the battery on screen: the simulator's while simulating, otherwise the real one.
    var history: BatteryHistory {
        get { simulation ? simHistory : realHistory }
        set { if simulation { simHistory = newValue } else { realHistory = newValue } }
    }
    var tasks: [ScheduledTask] = []
    var taskLog: [ScheduleLogEntry] = []
    /// What the app's own read-only probe found (or the simulation's pretend Mac).
    private var localProbe: HardwareProbe = .none
    /// The probe Plateau goes by. Architect 8: in normal mode, while the helper is connected, its probe's
    /// control mechanisms win (it runs as root and is what writes); the app's readings keep its own.
    var probe: HardwareProbe {
        get { launchMode == .normal ? localProbe.preferringControls(of: link.probeFromHelper) : localProbe }
        set { localProbe = newValue }
    }
    /// Architect 10: macOS's limit as read, and what a limit Plateau sent is waiting for (Core).
    private(set) var macOSLimitTracker = MacOSLimitTracker()
    /// macOS's own charge limit (read-only, refreshed about once a minute in normal mode).
    var systemLimit: SystemChargeLimit? {
        get { macOSLimitTracker.reading }
        set { macOSLimitTracker.reading = newValue }
    }
    /// True while on battery, when `systemLimit` is an earlier report kept through macOS's silence. macOS doesn't
    /// always report its Charge Limit on battery: `pmset -g battlimit` can say "No battery level limits
    /// set" although the limit is still set. Seen on this Mac on 2026-12-19: silent from 00:40 to 20:20
    /// after a night unplugged and asleep, 80% again as soon as the charger went in. Unplugged while
    /// awake at 20:58 the same day, it kept reporting 80%. What starts the silence isn't known.
    var macOSLimitFromEarlierReport: Bool { macOSLimitTracker.fromEarlierReport }
    /// The last limit macOS reported, saved with Plateau's state (`MacOSLimitTracker.ReportedLimit`).
    typealias ReportedLimit = MacOSLimitTracker.ReportedLimit
    private(set) var lastReportedLimit: ReportedLimit? {
        get { macOSLimitTracker.lastReported }
        set { macOSLimitTracker.lastReported = newValue }
    }
    /// Renderer-only: the macOS limit to pretend with `previewProbe`.
    var previewMacOSLimit: Int?
    /// Renderer-only: pretend the policy lets Plateau set macOS's limit and a change is on record.
    var previewMacOSLimitWritable = false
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
        if !simulation, let lifted = controller.macOSLimitLiftedFrom, canSetMacOSLimit { return lifted }
        if let p = pendingMacOSLimit, canSetMacOSLimit { return p.value }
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
    /// A limit sent to macOS and not yet seen in `battlimit`, with when it was sent.
    private(set) var pendingMacOSLimit: (value: Int, sentAt: Date)? {
        get { macOSLimitTracker.pending.map { ($0.value, $0.sentAt) } }
        set { macOSLimitTracker.pending = newValue.map { MacOSLimitTracker.Pending(value: $0.value, sentAt: $0.sentAt) } }
    }
    /// How long a sent limit is shown before `battlimit` must confirm it.
    static let pendingMacOSLimitWindow = MacOSLimitTracker.pendingWindow
    /// A limit sent mid-charge that macOS hasn't taken yet (`MacOSLimitTracker.Awaiting`).
    typealias MacOSLimitAwaiting = MacOSLimitTracker.Awaiting
    private(set) var macOSLimitAwaitingNextPercent: MacOSLimitAwaiting? {
        get { macOSLimitTracker.awaiting }
        set { macOSLimitTracker.awaiting = newValue }
    }
    /// macOS charging past its own limit on purpose (a periodic full charge or Charge to Full Now).
    private(set) var macOSFullCharge = MacOSFullChargeWatch()
    static let awaitingGrace = MacOSLimitTracker.awaitingGrace
    /// The longest Plateau waits with neither happening.
    static let awaitingCap = MacOSLimitTracker.awaitingCap

    /// True when macOS itself is pausing charging at this level, so Plateau doesn't need to.
    func macOSPausesCharging(at percent: Int) -> Bool {
        limitHold != nil ? macOSHoldsPause(at: percent) : limitHeldByMacOS && percent >= limitInForce
    }
    /// The conversation with the helper: what was sent, what it confirmed, its policy.
    private(set) var link = HelperLink()
    var helper: HelperConnection { link.connection }
    /// Connected, or in error: a reply that timed out doesn't mean the helper isn't there (engineer r1
    /// minor 2), so a hand-back still goes. Not when it's missing, nor when it speaks another version
    /// (the link sends that one its reset).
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
    /// twice never looks like nothing happened (UX r3 R3-3). Messages from readings, which repeat on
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

    /// The bar appears silently; VoiceOver hears it too (UX r1 M9). Not in tests.
    private func announce(_ m: String) {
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
    /// "On battery" and refuse Top up for a reading's time (code r4 MINOR 2).
    private var chargerReleasedSinceReading = false
    /// Keep the Mac awake for a while. Not saved: a hold never outlives this session.
    var sleepControl = SleepControl() { didSet { if sleepControl != oldValue { updateSleepControlAssertion() } } }
    /// True when keep-awake really holds a power assertion (normal mode only; pretend in simulation-only mode).
    var sleepControlIsReal: Bool { launchMode == .normal }

    var settings = ChargeSettings() { didSet { if settings != oldValue { save(); scheduleReevaluate() } } }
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
    /// The last change the helper confirmed, and when: shown so a rule's action can be seen (UX r1 M6).
    var energyModeLastSwitched: EnergyModeChange?
    /// Failed tries in a row; at `energyModeMaxTries` Plateau stops until the situation changes.
    var energyModeFailures = 0
    var energyModeLastSwitchedAt: Date?
    /// macOS's Energy Mode per source as last read (`pmset -g custom`, once a minute); nil before a read.
    var energyModeReading: EnergyModeReading?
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
    /// Use the synthetic battery instead of the real one (always on in simulation-only mode).
    /// Energy use per app: the real one reads `top`; the simulator's is pretend; tests use their hook.
    @ObservationIgnored private lazy var realEnergy: EnergyMonitor = {
        if let hooks { return EnergyMonitor(read: hooks.readEnergy ?? { .rows([]) }, nameFor: { ($0.command, false) }) }
        return EnergyMonitor()
    }()
    @ObservationIgnored private lazy var simulatedEnergy = EnergyMonitor.simulated()
    var energy: EnergyMonitor { simulation || launchMode == .simulationOnly ? simulatedEnergy : realEnergy }

    var simulation = false {
        didSet {
            guard simulation != oldValue else { return }
            // Nothing started on one side carries over to the other: a discharge, Top up or
            // calibration started in the simulator must never run on the real Mac (and a real one
            // isn't continued on the synthetic battery). A real lift of macOS's limit stays on record:
            // it describes macOS, so leaving the simulator puts it back as usual. Not while loading:
            // a relaunch keeps what was running.
            lastNotificationState = nil   // the other side's state is not a transition to post
            chargerReleasedSinceReading = false   // a Stop on one side says nothing about the other's charger (code r5 minor 5)
            weakCharger = WeakChargerWatch()   // nor is the other side's charger
            if !isLoading {
                controller.stopDischarge()
                controller.stopTopUp()
                controller.stopCalibration()
                controller.endHolds(now: currentDate())
            }
            save()
            // Leaving real control: hand the hardware straight back to macOS instead of waiting for the watchdog.
            // Entering the simulator: the real battery's read failures aren't the pretend battery's (UI r6 M1).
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
    /// When a put-back after Top up or calibration asked for a fresh reading of macOS's limit.
    private var putBackReadAfter: Date?
    /// When the app last saw macOS's limit check running or ending. A reading of macOS's limit from
    /// before then can show the check's own limit, not the person's: a lift waits for a later one.
    var macOSLimitCheckSeen: Date?
    private var systemLimitReadInFlight = false
    private var lastPersist = Date()
    /// When the battery was last read; a reading older than `staleReadingGrace` isn't shown.
    private var lastGoodRead: Date?
    static let staleReadingGrace: TimeInterval = 15
    private let defaults: StateStore?
    private let helperQueue = DispatchQueue(label: "com.plateau.app.helper")
    let hooks: AppHooks?   // internal: the model's extensions read through it too
    /// Nil while rendering screenshots and in tests that don't supply one: nothing is posted then.
    let notifier: NotificationPort?
    private var notificationPlanner = NotificationPlanner()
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
    /// Whether the helper's launchd file is installed, whether or not it's answering.
    func helperFilesInstalled() -> Bool {
        hooks.map { $0.helperFilesInstalled?() ?? false }
            ?? FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/com.plateau.helper.plist")
    }

    /// Where saved state lives. Tests pass a temporary suite and folder, never the real ones.
    struct Storage {
        var defaults: StateStore
        var historyDirectory: URL
    }
    private let storageOverride: Storage?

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

    var features: [FeatureStatus] { withSetupWords(Self.withEnergyFeature(matrixFeatures)) }

    /// Energy use per app is read from `top` (app-side); the matrix (AppCore/Capabilities.swift) predates
    /// it and still says "not implemented". Corrected here; since the Core split it could move into the matrix.
    static func withEnergyFeature(_ list: [FeatureStatus]) -> [FeatureStatus] {
        list.map { f in
            guard f.id == .appEnergy, f.state == .notImplemented else { return f }
            return FeatureStatus(id: f.id, state: .approximate,
                                 detail: "Each app's energy impact, the score Activity Monitor shows. A relative number, not watts.",
                                 technical: "/usr/bin/top -o power (read-only, no privileges)")
        }
    }

    private var matrixFeatures: [FeatureStatus] {
        if let previewProbe {
            return FeatureMatrix.evaluate(probe: previewProbe, helperConnected: previewMacOSLimitWritable,
                                          policy: previewMacOSLimitWritable ? WritePolicy(macOSChargeLimit: true) : .disabled,
                                          macOSLimit: previewMacOSLimit)
        }
        if simulation {
            // The simulator has no Energy Mode of its own, so the High Power rules never act there
            // (`canSwitchEnergyMode`): not listed as simulated. Changed here; since the Core split it could move into the matrix.
            return FeatureMatrix.evaluate(probe: Self.demoProbe, helperConnected: true,
                                          policy: WritePolicy(adapterControl: true, macOSChargeLimit: true, powerMode: true)).map { f in
                guard f.id == .highPowerRules else { return f }
                return FeatureStatus(id: f.id, state: .unsupported,
                                     detail: "The simulator has no Energy Mode of its own, so the High Power rules stay off here. Open Plateau normally to see whether they can run on this Mac.",
                                     technical: f.technical, label: "Not in the simulator")
            }
        }
        return FeatureMatrix.evaluate(probe: probe, helperConnected: helper == .connected, policy: policy, macOSLimit: macOSLimit)
    }

    func feature(_ id: FeatureID) -> FeatureStatus? { features.first { $0.id == id } }
    func isUsable(_ id: FeatureID) -> Bool { feature(id)?.state == .works }

    /// True when the UI should reflect this Mac's real capabilities (normal mode, or the renderer's preview).
    var realCapabilities: Bool { !simulation || previewProbe != nil }

    /// Whether a control for this feature can do anything right now.
    func canUse(_ id: FeatureID) -> Bool { Self.canUse(id, in: features, realCapabilities: realCapabilities) }

    /// The simulator pretends everything works. Otherwise a feature can be used only when its row says
    /// it works (exactly or approximately); a feature with no row can't be.
    static func canUse(_ id: FeatureID, in features: [FeatureStatus], realCapabilities: Bool) -> Bool {
        guard realCapabilities else { return true }
        guard let state = features.first(where: { $0.id == id })?.state else { return false }
        return state == .works || state == .approximate
    }

    var isEnforced: Bool {
        let chargerOffWorks = canUse(.discharge)
        if !requested.adapterEnabled && !chargerOffWorks { return false }
        // The charger counts as off only once the helper (or the simulator) confirms it (architect r2
        // MAJOR): a refusal, a write that failed or another user's control all leave
        // it on, and "Discharging" must not show beside a charger that's still charging.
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
    }

    private func restartTimer() {
        timer?.invalidate()
        guard hooks == nil else { return }   // tests drive tick() themselves
        guard launchMode == .normal || simulation else { return }
        let t = Timer(timeInterval: updateInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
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
        putBackMacOSLimitOnQuit()
        // The charger always comes back on.
        let request = HelperRequest(command: .reset)
        // A check running now would otherwise go on unseen until the helper misses the app's polls. Not
        // the person's Stop: it runs again the next time Plateau runs.
        let stop = setupCheckInProgress(now: currentDate()) ? HelperRequest(command: .stopCheck, appQuitting: true) : nil
        if hooks != nil {
            if let stop { helperSend(stop) { _ in } }
            helperSend(request) { _ in }
            return
        }
        if let stop { _ = try? HelperClient.send(stop) }
        _ = try? HelperClient.send(request)   // synchronous: the app is about to exit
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
        if let hooks { hooks.sendToHelper(request, done); return }
        let callback = MainActorCallback(done)
        helperQueue.async {
            let result = Result { try HelperClient.send(request) }
            DispatchQueue.main.async { MainActor.assumeIsolated { callback.call(result) } }
        }
    }

    /// The reset owed to the helper since the battery reading went (code r7 MAJOR 2). Sent at once, then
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
        pendingReevaluate?.cancel()
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.tick(advanceSimulation: false) } }
        pendingReevaluate = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    // MARK: Tick

    func tick(advanceSimulation: Bool = true) {
        let now = currentDate()
        sleepControl.expire(now: now)   // before the battery read, which can return early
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
                // A present fault: a solid warning (`warnings`), not a dashed notice.
                notices = []
                batteryReadFailing = true
                // UX r4 M4: an old reading isn't shown as live for long. Past the grace it's dropped, so the
                // chip, gauge and menu bar stop saying "Discharging" while the helper's watchdog (no
                // heartbeats are sent without a reading) puts the charger back to normal.
                // At least one and a half update intervals, so one failed read at a slow interval doesn't blank it (code r5 minor 4).
                let grace = max(Self.staleReadingGrace, updateInterval * 1.5)
                if let last = lastGoodRead, now.timeIntervalSince(last) >= grace || now < last { snapshot = nil }
                if snapshot == nil && !readingLost {
                    // UI r5 M1/M2: nothing Plateau asked for stands without a reading, so nothing is shown
                    // as running: not the last mode, not a charger held off.
                    readingLost = true
                    updateSleepAssertion(false)   // nothing to charge towards without a reading (code r5 minor 8)
                    requested = .passthrough
                    chargerHeldOff = false
                    chargerReleasedSinceReading = false
                    // Hand the hardware back now, as on switching to the simulator, so "stopped" is true at
                    // once rather than when the helper's watchdog acts (code r6 MAJOR 2).
                    // Owed until a reply confirms it: sent now and every few seconds after (code r7 MAJOR 2).
                    handBackOwed = true
                    lastHandBackTry = .distantPast
                    finishHandBack(now: now)
                    // Nor does it come back with the reading, switching the charger off unasked (code r5 MAJOR 3).
                    var stopped: [String] = []
                    if let t = controller.manualDischargeTarget { stopped.append("the discharge to \(t)%"); controller.stopDischarge() }
                    if controller.topUpActive { stopped.append("Top up"); controller.stopTopUp() }
                    if controller.calibration != nil { stopped.append("the calibration"); controller.stopCalibration() }
                    if controller.pausedAt != nil { stopped.append("the pause in charging") }
                    controller.endHolds(now: now)
                    if !stopped.isEmpty {
                        say("Plateau stopped \(stopped.joined(separator: " and ")): it can't read the battery. Start it again once the battery reads.")
                    }
                }
                // A limit changed for the Top up, calibration or pause just stopped is put back now, not when
                // the battery next reads: it would charge to 100%, or not at all, meanwhile (code r6 MAJOR 2).
                if readingLost { finishHandBack(now: now) }
                if readingLost && controller.macOSLimitLiftedFrom != nil { refreshSystemLimit(now: now); manageMacOSLimitLift() }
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
        let holding = controller.pausedAt != nil || controller.heatHoldAt != nil
        inForce.chargeLimit = (holding && !simulation ? controller.macOSLimitLiftedFrom : nil) ?? limitInForce
        // A feature that can't run on this Mac doesn't steer the rules, whatever was saved for it (the
        // switches show it off). Saved settings are left as they are for a Mac or policy where it can.
        if !canUse(.heatProtection) { inForce.heatProtectionEnabled = false }
        // UX r4 M2: a saved Automatic discharge doesn't steer where it can't run (the switch shows it off).
        if !canUse(.discharge) { inForce.automaticDischarge = false }
        let charging = s.isCharging || s.amperageMA > 50
        let plateauExplains = controller.topUpActive || controller.calibration != nil
            || controller.macOSLimitLiftedFrom != nil || pendingMacOSLimit != nil
            || macOSLimitAwaitingNextPercent != nil || chargerHeldOff
        macOSFullCharge.update(macOSLimit: limitHeldByMacOS ? macOSLimit : nil, percent: s.percent,
                               pluggedIn: s.isPluggedIn, charging: charging, plateauExplains: plateauExplains, now: now)
        let out = controller.step(s, settings: inForce, now: now, chargerHeldOff: chargerHeldOff,
                                  macOSChargingToFull: macOSFullCharge.chargingPastLimit && charging,
                                  canHoldLimit: canHoldLimit, canSwitchCharger: canUse(.discharge))
        requested = out
        if !simulation { manageMacOSLimitLift() }

        if simulation {
            sim.apply(out)
            // The simulator switches the charger at once: show it now, not one reading later (UX r3 R3-1).
            chargerHeldOff = sim.chargerHeldOff
            notices = previewProbe.map { explain(out, probe: $0, policy: .disabled, helper: .notInstalled,
                                                 macOSPauses: macOSPausesCharging(at: s.percent)) } ?? []
        } else {
            enforce(out, now: now)
        }
        let neededFeature: FeatureID = out.adapterEnabled ? .chargeLimit : .discharge
        updateSleepAssertion(launchMode == .normal && !simulation && out.preventSleep && isEnforced && isUsable(neededFeature))
        // Judged by the charger Plateau has confirmed off, not by what it asked for.
        weakCharger.update(adapterWatts: chargerHeldOff ? nil : s.adapterRatedWatts, systemPowerW: s.systemPowerW, now: now)
        updateNotifications(s, out: out, now: now)
        if powerBreakdown.wanted { requestPowerSample() }
        if history.record(s) && now.timeIntervalSince(lastPersist) > 300 { persist() }
        // The schedule is the real battery's: it waits while simulating (as if the Mac were asleep), so
        // a task never runs against pretend data or changes saved settings from the simulator.
        if !simulation { runSchedule(now: now) }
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
            limitEnforced: simulation || macOSPausesCharging(at: s.percent))
        defer { lastNotificationState = state }
        guard let notifier else { return }
        let before = notificationPlanner
        for note in notificationPlanner.plan(previous: lastNotificationState, current: state, settings: notificationSettings,
                                             isSimulation: simulation, now: now) {
            notifier.post(note)
        }
        if notificationPlanner != before { save() }
    }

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
            guard helperWasConnected else { return nil }
            let since = helperUnreachableSince ?? now
            helperUnreachableSince = since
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
        guard !systemLimitReadInFlight, now.timeIntervalSince(lastSystemLimitRead) >= interval else { return }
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

    /// How long a good reading of macOS's limit stands in for failed re-reads.
    static let systemLimitGrace = MacOSLimitTracker.grace

    /// Takes in a reading of macOS's limit (decisions: `MacOSLimitTracker.absorb`).
    func absorbSystemLimit(_ reading: SystemChargeLimit, now: Date) {
        let battery = snapshot.map { MacOSLimitTracker.Battery(percent: $0.percent, pluggedIn: $0.isPluggedIn, charging: $0.isCharging) }
        let waitingFor = macOSLimitTracker.pending?.value ?? macOSLimitTracker.awaiting?.value
        let outcome = macOSLimitTracker.absorb(reading, battery: battery, now: now)
        if outcome.reportChanged { save() }
        // A pause's limit macOS never took ends the pause, which says so itself (`manageMacOSLimitLift`).
        let aPauses = limitHold != nil && waitingFor == limitHold
        if let message = outcome.message, !aPauses { lastActionMessage = message }
    }

    static let limitNotReportedOnBattery = MacOSLimitTracker.notReportedOnBattery

    static func shown(_ limit: Int?) -> String { MacOSLimitTracker.shown(limit) }

    /// Sends the requested state to the helper and explains, in plain words, anything that can't be enforced.
    private func enforce(_ out: ControlOutput, now: Date) {
        notices = explainNow(out)
        sendToHelper(out, now: now)
    }

    static let batteryUnreadableNotice = "Battery status unreadable."
    static let readingLostReason = (full: "Plateau can't read the battery right now", short: "Battery unreadable")

    /// The helper has had `chargerOffNoticeDelay` to confirm the charger back on.
    var chargerReturnOverdue: Bool {
        guard let at = chargerOnAskedAt else { return true }
        let now = currentDate()
        return now < at || now.timeIntervalSince(at) >= Self.chargerOffNoticeDelay
    }

    private var chargerOffOverdue: Bool {
        guard let at = chargerOffAskedAt else { return true }
        let now = currentDate()
        return now < at || now.timeIntervalSince(at) >= Self.chargerOffNoticeDelay
    }

    private func explainNow(_ out: ControlOutput) -> [String] {
        explain(out, probe: probe, policy: policy, helper: helper, macOSPauses: macOSPausesCharging(at: snapshot?.percent ?? 0))
    }

    /// A helper reply can confirm (or end) the charger being off between readings: take it in at once, so
    /// a discharge that has started isn't shown as "Not enforced" until the next reading (UX r3 R3-1).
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
            n.append(MacOSFullChargeWatch.notice(limit: limit, charging: snapshot.map { $0.isCharging || $0.amperageMA > 50 } ?? false))
        }
        if macOSLimitFromEarlierReport, macOSLimitAwaitingNextPercent == nil {
            n.append("macOS isn't reporting its Charge Limit on battery right now. Plateau goes by the last limit it reported: \(Self.shown(macOSLimit)).")
        }
        if let a = macOSLimitAwaitingNextPercent, snapshot?.isPluggedIn == false {
            n.append("macOS isn't reporting its Charge Limit on battery right now. Plateau will check for the \(a.value)% once the charger is connected.")
        } else if out.limitHold != nil, pauseOnItsWay {
            if !holdTaken { n.append(Self.pauseOnItsWayNotice) }
        } else if let a = macOSLimitAwaitingNextPercent {
            n.append("macOS switches to the \(a.value)% Charge Limit when the battery's percentage next changes: it doesn't change the limit mid-charge. Until then it keeps \(Self.shown(macOSLimit)).")
        }
        if !simulation, case .unknown(let why)? = systemLimit?.reading, why == Self.limitNotReportedOnBattery {
            n.append("\(why), so Plateau will read it when you plug in.")
        }
        if let back = macOSLimitPutBackWaiting {
            let why = helper != .connected ? "the helper is connected again"
                : !policy.macOSChargeLimit ? "setting macOS's limit is allowed again" : "it can be changed again"
            n.append("macOS's Charge Limit is still \(Self.shown(macOSLimit)), as Plateau set it for a while. Plateau will put \(back)% back once \(why), or you can set it in System Settings → Battery.")
        }
        // On battery nothing is charging, so there's nothing to pause; nor with the charger asked off.
        if !out.allowCharging && out.adapterEnabled && !macOSPauses && effectivelyPluggedIn && out.limitHold == nil {
            if limitHeldByMacOS {
                n.append("Charging goes on to macOS's \(limitInForce)% Charge Limit: on this Mac only that limit stops charging.")
            } else if !nothingHoldsALimit {
                // With macOS's limit off, the limit row says so and how to turn it on (UX audit #2).
                n.append("Nothing pauses charging at \(limitInForce)% on this Mac: only macOS's Charge Limit can, in System Settings → Battery.")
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
            // releases a pause held for an older app (architect r2 minor 2). Once per mismatch.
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
        link.forgetLastSent()
        tick(advanceSimulation: false)
        // A heat pause has just ended for the sleep: its limit goes back before the Mac sleeps, not at the
        // next reading. (A pause the user asked for stays, and so do Top up and calibration.)
        if canSetMacOSLimit, temporaryLimitWanted == nil { putBackMacOSLimitDirectly() }
        link.willSleep()
    }

    /// After wake: assume nothing about the charger; the helper's next reply says what it holds.
    func systemDidWake() {
        controller.sleepPending = false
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
        guard canSetMacOSLimit else { completion?(.failed); return }
        // Steps of 5, as the gauge, the stepper and System Settings offer: a link's 83 is never
        // written (no other value has been tried on this Mac).
        let value = LimitInput.snap(Double(v), range: LimitInput.macOSRange, step: LimitInput.step(macOSLimit: true))
        guard value != limitInForce else { completion?(.done); return }
        if controller.macOSLimitLiftedFrom != nil {
            // Changed for Top up, calibration or a pause: the new limit is the one to put back afterwards.
            controller.macOSLimitLiftedFrom = value
            settings.chargeLimit = value
            completion?(.done)
            return
        }
        sendMacOSLimit(value, updateSetting: true, completion: completion)
    }

    /// Sends one limit to the helper. `updateSetting`: Plateau's own saved limit follows (and is put
    /// back if the change fails). `completion` gets whether the helper confirmed it.
    private func sendMacOSLimit(_ value: Int, updateSetting: Bool, onlyIfUnchanged: Bool = false, expected: Int? = nil,
                                completion: ((MacOSLimitSend) -> Void)? = nil) {
        pendingMacOSLimit = (value, currentDate())
        macOSLimitAwaitingNextPercent = nil
        // Sends can overlap (arrow keys on the slider): only the latest one's outcome is acted on, or
        // an older failure arriving late would undo the newer value.
        macOSLimitSendCount += 1
        let sendNumber = macOSLimitSendCount
        // What to put back if the latest send fails: the setting before this run of overlapping sends.
        if macOSLimitSendsOutstanding == 0 { settingBeforeMacOSLimitSends = settings.chargeLimit }
        macOSLimitSendsOutstanding += 1
        if updateSetting { settings.chargeLimit = value }
        let request = HelperRequest(command: .setMacOSLimit, macOSLimit: value, onlyIfUnchanged: onlyIfUnchanged ? true : nil,
                                    macOSLimitExpected: expected)
        helperSend(request) { [weak self] r in
            guard let self else { return }
            var failure: String?
            var changedElsewhere = false
            switch r {
            case .success(let resp):
                failure = self.link.absorb(resp, now: self.currentDate())
                changedElsewhere = resp.macOSLimitChangedElsewhere == true
            case .failure(let e): failure = "\(e)"
            }
            self.macOSLimitSendsOutstanding = max(0, self.macOSLimitSendsOutstanding - 1)
            let superseded = sendNumber != self.macOSLimitSendCount
            if let failure, !superseded {
                self.pendingMacOSLimit = nil
                if updateSetting { self.settings.chargeLimit = self.settingBeforeMacOSLimitSends }      // the change didn't happen
                if !changedElsewhere { self.lastActionMessage = "macOS's Charge Limit wasn't changed: \(failure)" }
            }
            completion?(failure == nil ? .done : changedElsewhere ? .changedElsewhere : .failed)
            self.lastSystemLimitRead = .distantPast       // re-read battlimit on the next tick
            self.tick(advanceSimulation: false)
        }
    }

    /// Counts macOS-limit sends, so a reply to one that a later send superseded is recognised.
    private var macOSLimitSendCount = 0
    private var macOSLimitSendsOutstanding = 0
    private var settingBeforeMacOSLimitSends = ChargeSettings().chargeLimit

    /// After a failed lift or put-back, wait this long before trying again.
    static let liftRetryDelay: TimeInterval = 30
    private var liftRetryAfter = Date.distantPast

    /// The limit macOS should hold for a while instead of the user's: a pause's level, else 100% for Top up
    /// and calibration (which charge to 100%), else none.
    private var temporaryLimitWanted: Int? {
        requested.limitHold ?? (controller.topUpActive || controller.calibration != nil ? 100 : nil)
    }

    /// The percentage of the pause that ended because macOS didn't hold it, until its limit is back.
    private var pauseNotHeld: Int?

    /// Where Plateau may set macOS's limit, it holds the temporary one above while that's wanted and puts the
    /// user's back when it isn't, including after a relaunch (both values are saved with the controller).
    private func manageMacOSLimitLift() {
        guard canSetMacOSLimit, macOSLimitSendsOutstanding == 0, currentDate() >= liftRetryAfter else { return }
        guard let wanted = temporaryLimitWanted else { putBackMacOSLimit(); return }
        putBackReadAfter = nil
        let isPause = requested.limitHold != nil
        guard controller.macOSLimitLiftedFrom != nil else {
            if let seen = macOSLimitCheckSeen, macOSLimitTracker.lastGood < seen { return }
            let back = limitInForce
            guard isPause ? wanted < back : wanted > back else { return }      // nothing to change
            controller.macOSLimitLiftedFrom = back
            controller.macOSLimitLiftedTo = wanted
            save()
            sendMacOSLimit(wanted, updateSetting: false) { [weak self] outcome in
                guard let self, outcome != .done else { return }
                self.liftRetryAfter = self.currentDate() + Self.liftRetryDelay
                self.controller.macOSLimitLiftedFrom = nil
                self.controller.macOSLimitLiftedTo = nil
                self.temporaryLimitFailed(isPause: isPause)
            }
            return
        }
        let held = controller.macOSLimitLiftedTo ?? 100
        if wanted != held {
            // A pause during Top up, or its end: one temporary limit follows another.
            controller.macOSLimitLiftedTo = wanted
            save()
            sendMacOSLimit(wanted, updateSetting: false, onlyIfUnchanged: true, expected: held) { [weak self] outcome in
                guard let self, let back = self.controller.macOSLimitLiftedFrom else { return }
                switch outcome {
                case .done: return
                case .changedElsewhere:
                    self.controller.macOSLimitLiftedFrom = nil
                    self.controller.macOSLimitLiftedTo = nil
                    self.temporaryLimitFailed(isPause: isPause)
                    if !isPause { self.controller.stopTopUp(); self.controller.stopCalibration() }
                    self.lastActionMessage = Self.changedWhileLiftedMessage(self.systemLimit?.effectiveLimit, back: back)
                case .failed:
                    self.liftRetryAfter = self.currentDate() + Self.liftRetryDelay
                    self.controller.macOSLimitLiftedTo = held
                    if isPause { self.temporaryLimitFailed(isPause: true) } else { self.save() }
                }
            }
        } else if isPause, pendingMacOSLimit == nil, macOSLimitAwaitingNextPercent == nil, snapshot?.isPluggedIn == true,
                  let now = systemLimit, !now.isUnknown, (now.effectiveLimit ?? 101) > wanted {
            // macOS never took the pause's limit, or it was changed elsewhere since: end the pause. The
            // put-back that follows tells the two apart.
            controller.endHolds(now: currentDate())
            pauseNotHeld = wanted
        }
    }

    /// macOS's limit couldn't be changed for what needed it: that stops, and says why.
    private func temporaryLimitFailed(isPause: Bool) {
        if isPause {
            controller.endHolds(now: currentDate())
            lastActionMessage = "Charging wasn't paused: macOS's Charge Limit couldn't be changed."
        } else {
            let what = controller.calibration != nil ? "Calibration" : "Top up"
            controller.stopTopUp()
            controller.stopCalibration()
            lastActionMessage = "\(what) stopped: macOS's Charge Limit couldn't be lifted to 100%."
        }
        save()
    }

    /// Nothing needs a temporary limit any more: the user's goes back.
    private func putBackMacOSLimit() {
        guard let back = controller.macOSLimitLiftedFrom else { return }
        // Decide on what macOS reports now, not on a reading up to a minute old: ask for a fresh
        // one and wait for it (synchronous in tests, a moment later in the app).
        let now = currentDate()
        if putBackReadAfter == nil {
            putBackReadAfter = now
            lastSystemLimitRead = .distantPast
            refreshSystemLimit(now: now)
        }
        guard let after = putBackReadAfter, macOSLimitTracker.lastGood >= after, systemLimit != nil else { return }
        putBackReadAfter = nil
        // Put back only what Plateau changed. The helper writes only if the preferences still hold what
        // Plateau wrote: a limit changed or switched off elsewhere (System Settings, another app) meanwhile
        // is the newer choice and stays, as it does for --reset and Put back original. battlimit
        // isn't the judge: it can list a second entry below 100% while the preferences hold Plateau's 100%.
        let held = controller.macOSLimitLiftedTo
        let notHeld = pauseNotHeld
        pauseNotHeld = nil
        controller.macOSLimitLiftedFrom = nil
        controller.macOSLimitLiftedTo = nil
        save()
        sendMacOSLimit(back, updateSetting: false, onlyIfUnchanged: true, expected: held) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .done:
                if let notHeld {
                    self.lastActionMessage = "Charging isn't paused: macOS didn't hold the limit at \(notHeld)%. Your \(back)% limit is back."
                }
            case .changedElsewhere:
                self.lastActionMessage = Self.changedWhileLiftedMessage(self.systemLimit?.effectiveLimit, back: back)
            case .failed:
                // Try again later, not straight away: the failure itself triggers a tick, and an
                // immediate retry would loop as fast as the helper can refuse.
                self.liftRetryAfter = self.currentDate() + Self.liftRetryDelay
                self.controller.macOSLimitLiftedFrom = back
                self.controller.macOSLimitLiftedTo = held
                self.save()
            }
        }
    }

    enum MacOSLimitSend: Equatable { case done, changedElsewhere, failed }

    /// Quitting while macOS's limit is changed for a while (Top up, calibration, a pause) puts it back now,
    /// not only at the next launch, which may never come. Only over Plateau's own value; on failure the next
    /// launch tries again. From the simulator too: a change on record is always a real one (the simulator
    /// never makes one), kept there to be put back, and the next launch may be in the simulator again.
    private func putBackMacOSLimitOnQuit() {
        guard putBackMacOSLimitDirectly() else { return }
        controller.stopTopUp()
        persist()
    }

    /// Puts the limit back at once, waiting for the helper's answer: for quitting and before sleep, when the
    /// next tick may never come or come hours later. True when there's nothing of Plateau's left to put back
    /// after it, false when nothing was changed or it failed (the record then stays for later).
    @discardableResult
    private func putBackMacOSLimitDirectly() -> Bool {
        guard let back = controller.macOSLimitLiftedFrom else { return false }
        let request = HelperRequest(command: .setMacOSLimit, macOSLimit: back, onlyIfUnchanged: true,
                                    macOSLimitExpected: controller.macOSLimitLiftedTo)
        var settled = false
        let done: @MainActor (Result<HelperResponse, Error>) -> Void = { [weak self] r in
            guard let self, case .success(let resp) = r else { return }
            guard resp.ok || resp.macOSLimitChangedElsewhere == true else { return }
            settled = true
            self.controller.macOSLimitLiftedFrom = nil
            self.controller.macOSLimitLiftedTo = nil
            self.putBackReadAfter = nil
            self.pauseNotHeld = nil
            if resp.ok { self.macOSLimitTracker.sent(back, at: self.currentDate()) }
            self.lastSystemLimitRead = .distantPast
        }
        if hooks != nil { helperSend(request, done) }
        else { done(Result<HelperResponse, Error> { try HelperClient.send(request) }) }   // synchronous
        return settled
    }

    static func changedWhileLiftedMessage(_ now: Int?, back: Int) -> String {
        "macOS's Charge Limit was changed to \(now.map { "\($0)%" } ?? "no limit") while Plateau had it changed, so Plateau left it there instead of putting \(back)% back."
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
    /// open it too (UX r1 M12). Nil only if neither is there; the page then names the file.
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
        return "Can't happen on this Mac as things stand: \(unavailableReason(feature).short.lowercased())."
    }

    /// Opens System Settings → Battery, where macOS's Charge Limit is changed. Changes nothing itself.
    func openBatterySettings() {
        guard hooks == nil, let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Why a discharge to `target` can't start now, whoever asks: the popover, the menu, a link, the
    /// schedule or Charge Control. The one place this is decided (architect #9); callers only word it.
    func dischargeRefusal(to target: Int) -> String? {
        if let why = dischargeUnavailable { return why.full }
        if let why = helperBusy { return why.full }
        guard let p = snapshot?.percent else { return "There's no battery reading yet" }
        if target >= p { return "Already at or below \(target)%" }
        return nil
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
            return "\(error)"
        }
        tick(advanceSimulation: false)
        return nil
    }

    func stopDischarge() {
        // UX r1 M2: an automatic discharge has no target to clear; stopping it switches the setting off.
        if controller.manualDischargeTarget == nil && automaticDischargeRunning {
            settings.automaticDischarge = false
            lastActionMessage = "Automatic discharge is off now. Switch it on again in Charge Control."
        }
        controller.stopDischarge()
        tick(advanceSimulation: false)
    }
    /// Plateau is discharging because of the automatic-discharge setting (not a manual discharge).
    /// Only where a discharge can actually run: a saved switch with no helper isn't a running discharge,
    /// and mustn't offer a solid "Stop discharge" (UX r3 R3-5).
    var automaticDischargeRunning: Bool {
        settings.automaticDischarge && controller.manualDischargeTarget == nil && requested.mode == .discharging
            && dischargeUnavailable == nil
    }
    /// Starts Top up, or returns why it didn't. Already on: nothing to do.
    @discardableResult
    func startTopUp() -> String? {
        guard !controller.topUpActive else { return nil }
        if let why = topUpBlocker?.full { return why }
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
    /// Every reason calibration can't start right now, in plain words.
    var calibrationBlockers: [String] {
        // When it can't run on this Mac at all, that's the only reason given: turning off macOS's limit
        // wouldn't help.
        if readingLost { return [Self.readingLostReason.full] }
        if !canUse(.calibration) { return [unavailableReason(.calibration).full] }
        if limitHeldByMacOS && !canSetMacOSLimit { return ["macOS's \(limitInForce)% Charge Limit would stop the charge to 100%. Turn it off in System Settings → Battery first"] }
        if let why = helperBusy { return [why.full] }
        return []
    }
    /// The first reason, for places with room for one line.
    var calibrationBlocker: String? { calibrationBlockers.first }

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

    // MARK: Quick actions (the popover's buttons and the menu-bar icon's right-click menu)

    /// A feature's state as shown on screen ("Needs helper", "Off: write unverified" …).
    func stateTitle(_ id: FeatureID) -> String? { feature(id).map { $0.title } }

    /// Why a feature that needs the helper can't run here, from its state: a sentence and a tile caption.
    func unavailableReason(_ id: FeatureID) -> (full: String, short: String) {
        // Which check it waits for, and how that check went (AppModel+FeatureGroups.swift).
        if let wait = featureWait(id) { return (wait.full(id), wait.short(id)) }
        switch feature(id)?.state {
        case .needsHelper?: return ("Needs Plateau's helper, which isn't installed or isn't answering", "Needs helper")
        case .writeDisabled?: return ("Off until it has passed its check on this Mac", "Off until checked")
        case .unsupported?: return ("This Mac doesn't have what this needs; Hardware & Safety says what's missing", "Not on this Mac")
        case let s?: return (feature(id)?.detail ?? s.displayTitle, s.displayTitle)
        case nil: return ("Not available", "Unavailable")
        }
    }

    /// Why Discharge can't run on this Mac or right now, whatever the charge.
    private var dischargeUnavailable: (full: String, short: String)? {
        let name = FeatureID.discharge
        if readingLost { return Self.readingLostReason }
        if !canUse(name) { return unavailableReason(name) }
        // UX r4 M1: not alongside a calibration, which would carry on regardless.
        if controller.calibration != nil { return ("Calibration is running; stop it first", "Calibrating") }
        if !effectivelyPluggedIn { return ("Plug in the charger to run from the battery while plugged in", "Plug in first") }
        return nil
    }

    /// Why Discharge can't start now: a full sentence and a caption short enough for a tile.
    var dischargeBlocker: (full: String, short: String)? {
        if let why = dischargeUnavailable { return why }
        if let why = helperBusy { return why }
        if let limit = macOSLoweringTo {
            return ("macOS is already bringing the battery down to its \(limit)% limit", "macOS is doing it")
        }
        if let p = snapshot?.percent {
            if p == limitInForce { return ("Already at the \(limitInForce)% limit", "At the limit") }
            if p < limitInForce { return ("Already below the \(limitInForce)% limit", "Below the limit") }
        }
        return nil
    }
    /// Why a discharge to `target` (Charge Control's own target) can't start now.
    func dischargeBlocker(to target: Int) -> (full: String, short: String)? {
        if let why = dischargeUnavailable { return why }
        if let why = helperBusy { return why }
        if let p = snapshot?.percent, p <= target { return ("The battery is already at \(p)%, at or below \(target)%", "Battery at \(p)%") }
        return nil
    }
    var topUpBlocker: (full: String, short: String)? {
        if readingLost { return Self.readingLostReason }
        // UX r1 M7: the reason follows the feature's state and says which check it waits for.
        if !canUse(.topUp) { return unavailableReason(.topUp) }
        if controller.calibration != nil { return ("Calibration is running; stop it first", "Calibrating") }
        if !effectivelyPluggedIn { return ("Plug in the charger first", "Plug in first") }
        if !controller.topUpActive, let why = helperBusy { return why }
        return nil
    }

    enum QuickAction: Equatable { case discharge, stopDischarge, topUp, stopTopUp, calibrate, stopCalibration, pause, resume }
    struct QuickItem: Equatable {
        var title: String
        var action: QuickAction
        /// Why it can't run now; nil when it can.
        var disabledReason: String?
    }

    /// The battery actions offered right now, in the popover's order. Stopping is always possible.
    var quickItems: [QuickItem] {
        var items: [QuickItem] = []
        if controller.manualDischargeTarget != nil || automaticDischargeRunning {
            items.append(QuickItem(title: "Stop discharge", action: .stopDischarge))
        } else if !settings.automaticDischarge {
            items.append(QuickItem(title: "Discharge to \(limitInForce)%", action: .discharge, disabledReason: dischargeBlocker?.full))
        }
        items.append(controller.topUpActive ? QuickItem(title: "Stop top up", action: .stopTopUp)
                     : QuickItem(title: "Top up to 100%", action: .topUp, disabledReason: topUpBlocker?.full))
        items.append(controller.calibration != nil ? QuickItem(title: "Stop calibration", action: .stopCalibration)
                     : QuickItem(title: "Calibrate", action: .calibrate, disabledReason: calibrationBlocker))
        items.append(controller.pausedAt != nil ? QuickItem(title: "Resume charging", action: .resume)
                     : QuickItem(title: "Pause charging", action: .pause, disabledReason: pauseBlocker?.full))
        return items
    }

    /// The Hardware & Safety row that explains why a quick action can't run, when the reason is that
    /// its feature can't be used on this Mac. Nil for a reason of the moment ("Plug in first", "At the
    /// limit", macOS's limit): that page has nothing to say about those.
    func explainingFeature(_ action: QuickAction) -> String? {
        guard let item = quickItems.first(where: { $0.action == action }), item.disabledReason != nil else { return nil }
        let name: FeatureID
        switch action {
        case .discharge: name = .discharge
        case .topUp: name = .topUp
        case .calibrate: name = .calibration
        case .pause: name = .pauseCharging
        case .stopDischarge, .stopTopUp, .stopCalibration, .resume: return nil
        }
        return canUse(name) ? nil : name.rawValue
    }

    enum TileOutcome: Equatable { case ran, explain(feature: String), nothing }

    /// A click on a popover tile: runs the action if it can run; otherwise says which Hardware & Safety
    /// row explains why (the view opens it), or nothing for a reason of the moment.
    func tap(_ action: QuickAction) -> TileOutcome {
        if let item = quickItems.first(where: { $0.action == action }), item.disabledReason == nil {
            run(action)
            return .ran
        }
        return explainingFeature(action).map { .explain(feature: $0) } ?? .nothing
    }

    /// Runs a quick action, unless it's one that can't run now.
    func run(_ action: QuickAction) {
        // A menu opened a moment ago can offer what's no longer possible: say why instead of nothing (UI r5 M2).
        guard let item = quickItems.first(where: { $0.action == action }) else { say("That isn't possible right now."); return }
        if let why = item.disabledReason { say(why); return }
        switch action {
        case .discharge: _ = startDischarge(to: limitInForce)
        case .stopDischarge: stopDischarge()
        case .topUp, .stopTopUp: toggleTopUp()
        case .calibrate: startCalibrationAfterConfirming()
        case .stopCalibration: stopCalibration()
        case .pause, .resume: togglePause()
        }
    }

    func startCalibration() {
        if let why = calibrationBlocker { say("Calibration didn't start: \(why.lowercasedFirst)."); return }
        controller.startCalibration(now: currentDate(), lowTarget: settings.calibrationLowPercent); tick(advanceSimulation: false)
    }
    func stopCalibration() { controller.stopCalibration(); tick(advanceSimulation: false) }
    /// Why a limit change from a link or a menu wouldn't take on this Mac: macOS's Charge Limit holds
    /// the battery and Plateau can't change it. Nil when it would take.
    var limitChangeBlocked: String? {
        guard limitHeldByMacOS && !canSetMacOSLimit else { return nil }
        return "The limit wasn't changed: macOS's Charge Limit (\(limitInForce)%) sets it on this Mac. Change it in System Settings → Battery."
    }

    /// Turns Low Power Mode on or off for one power source. macOS keeps Energy Mode per source, and the
    /// other source's setting (High Power on the charger, say) is the user's. No source: the one in use,
    /// as macOS reports it (not counting a charger Plateau has switched off as connected).
    /// `completion` gets the helper's answer: nil when it changed, else why not (a scheduled task logs it).
    /// `byRule`: a Low Power rule's change (AppModel+EnergyMode.swift). Any other call is the user's (a
    /// switch, a scheduled task, a link): their newest choice for that source, so a rule's change still
    /// waiting there is dropped, and so is the low-battery rule's Low Power to put back on battery.
    /// `offMode`: the mode "off" sets (Automatic but for the low-battery rule's put-back).
    func setLowPowerMode(_ on: Bool, source: PowerSourceScope? = nil, byRule: Bool = false, offMode: EnergyMode = .automatic,
                         completion: ((String?) -> Void)? = nil) {
        // Without a reading the power source in use isn't known (UI r5 M2).
        if source == nil && !simulation && snapshot == nil {
            say("Low Power Mode wasn't changed: Plateau can't read the battery, so it doesn't know which power source is in use.")
            completion?("the battery can't be read")
            return
        }
        let inUse: PowerSourceScope = (snapshot?.isPluggedIn ?? false) ? .charger : .battery
        let source = source ?? inUse
        if !byRule && !simulation {
            lowPowerPending.removeAll { $0.change.source == source }
            if source == .battery { lowRuleBatteryBefore = nil }
        }
        if simulation {
            // The simulator keeps one setting: only a change for the source in use shows.
            if source == inUse { sim.lowPowerMode = on }
            tick(advanceSimulation: false); completion?(nil); return
        }
        guard canSwitchEnergyMode else {
            let why = unavailableReason(.lowPowerMode).full.lowercasedFirst
            say("Low Power Mode wasn't changed: \(why).")
            completion?(why)
            return
        }
        // Low Power Mode is Energy Mode's Low Power. Off means Automatic, but only over Low Power: a
        // source that already has it off (High Power, say) stays as it is. Two signals say whether it's
        // on: macOS's live flag, for the source in use, and the Energy Mode reading, up to a minute old.
        // Either one saying "on" is enough to send; nothing is sent only when the reading says it's off
        // and the flag doesn't disagree, or with no reading when the flag says off.
        let flagLow: Bool? = source == inUse ? snapshot?.lowPowerMode : nil
        let readingLow: Bool? = energyModeReading?.mode(for: source).map { $0 == .low }
        let alreadyOff = flagLow != true && (readingLow == false || (readingLow == nil && flagLow == false))
        if !on, alreadyOff {
            completion?(nil)
            return
        }
        let mode: EnergyMode = on ? .low : offMode
        helperSend(HelperRequest(command: .setEnergyMode, energyMode: mode, energyModeSource: source)) { [weak self] r in
            var why: String?
            switch r {
            case .success(let resp) where !resp.ok: why = resp.error ?? "the helper refused"
            case .failure: why = "the helper didn't answer"
            default: break
            }
            if let why { self?.lastActionMessage = "Low Power Mode wasn't changed: \(why)." }
            else {
                self?.energyModeChanged(source)
                // The newest choice for this source: a High Power rule's change still being retried there
                // (a put-back, say) gives way to it.
                if self?.energyModePending?.source == source { self?.energyModePending = nil }
            }
            self?.tick(advanceSimulation: false)
            completion?(why)
        }
    }

    // MARK: Schedule

    func runSchedule(now: Date) {
        let scheduler = Scheduler()
        var changed = false
        for i in tasks.indices {
            let (updated, disposition) = scheduler.evaluate(tasks[i], now: now, catchUpMissed: catchUpMissed)
            guard let disposition else { continue }
            tasks[i] = updated
            changed = true
            switch disposition {
            case .run(let occ):
                // An outcome the helper decides later replaces the first one in the log (UX r2 R2-1:
                // "Done" was written before the helper answered). A reply can come before the entry exists.
                var settled: String?
                var entryID: UUID?
                let outcome = perform(updated.action) { [weak self] final in
                    guard let self else { return }
                    guard let id = entryID, let i = self.taskLog.firstIndex(where: { $0.id == id }) else { settled = final; return }
                    self.taskLog[i].outcome = final
                    self.save()
                }
                entryID = log(updated, occurrence: occ, outcome: settled ?? outcome)
            case .skip(let occ):
                log(updated, occurrence: occ, outcome: "Missed (Mac asleep or app not running)")
            }
        }
        if changed { save() }
    }

    @discardableResult
    private func log(_ t: ScheduledTask, occurrence: Date, outcome: String) -> UUID {
        let entry = ScheduleLogEntry(taskID: t.id, action: t.action, occurrence: occurrence, ranAt: currentDate(), outcome: outcome)
        taskLog.insert(entry, at: 0)
        if taskLog.count > 200 { taskLog.removeLast(taskLog.count - 200) }
        return entry.id
    }

    static let sentToHelperOutcome = "Sent to the helper; waiting for its answer"

    /// Runs a scheduled action and returns its outcome. Where the helper decides (macOS's Charge Limit),
    /// that first outcome says so and `settle` later gets the final one.
    @discardableResult
    func perform(_ action: ScheduleAction, settle: ((String) -> Void)? = nil) -> String {
        if action == .pauseCharging {
            if controller.pausedAt != nil { return "Skipped: charging is already paused." }
            return startPause().map { "Skipped: \($0.lowercasedFirst)." } ?? "Done"
        }
        if canSetMacOSLimit {
            switch action {
            case .setChargeLimit(let v):
                let doneText = v < LimitInput.macOSRange.lowerBound
                    ? "Set macOS's Charge Limit to \(LimitInput.macOSRange.lowerBound)% (the lowest Plateau sets)" : "Done"
                setMacOSLimit(v) { result in
                    switch result {
                    case .done: settle?(doneText)
                    case .changedElsewhere: settle?("Skipped: macOS's Charge Limit was changed elsewhere meanwhile")
                    case .failed: settle?("Failed: macOS's Charge Limit wasn't changed")
                    }
                }
                return Self.sentToHelperOutcome
            default: break
            }
        } else if limitHeldByMacOS {
            switch action {
            case .setChargeLimit:
                return "Skipped: macOS's Charge Limit (\(limitInForce)%) sets the limit on this Mac. Change it in System Settings → Battery."
            default: break
            }
        }
        if case .startCalibration = action, !calibrationBlockers.isEmpty {
            return "Skipped: \(calibrationBlockers.joined(separator: "; "))"
        }
        let needs: FeatureID?
        switch action {
        case .setChargeLimit(let v): settings.chargeLimit = v; needs = .chargeLimit
        case .startCalibration: startCalibration(); needs = .calibration
        case .topUp:
            if let why = startTopUp() { return "Skipped: \(why.lowercasedFirst)." }
            needs = .topUp
        case .pauseCharging: return "Done"      // answered above
        case .dischargeTo(let v):
            if let why = startDischarge(to: v) { return "Skipped: \(why.lowercasedFirst)." }
            needs = .discharge
        case .lowPowerMode(let on):
            // Through the helper: logged when it answers, not before (UX r2 R2-1).
            if !simulation && canSwitchLowPowerMode {
                setLowPowerMode(on) { why in settle?(why.map { "Failed: Low Power Mode wasn't changed: \($0)" } ?? "Done") }
                return Self.sentToHelperOutcome
            }
            setLowPowerMode(on); needs = .lowPowerMode
        }
        if let needs, !isUsable(needs) { return "Ran, but not enforced on this Mac (\(feature(needs).map { $0.state.displayTitle.lowercased() } ?? "unavailable"))" }
        return "Done"
    }

    /// What a task with this action would do on this Mac as things stand, when that isn't simply what
    /// it says: shown under the schedule form before the task is added. Mirrors `perform(_:)`.
    func scheduleHint(for action: ScheduleAction) -> String? {
        if canSetMacOSLimit {
            switch action {
            case .setChargeLimit(let v) where v < LimitInput.macOSRange.lowerBound:
                let lowest = LimitInput.macOSRange.lowerBound
                return "Plateau sets macOS's Charge Limit no lower than \(lowest)%, so this would set \(lowest)%."
            default: break
            }
        } else if limitHeldByMacOS {
            switch action {
            case .setChargeLimit:
                return "macOS's Charge Limit (\(limitInForce)%) sets the limit on this Mac, so this task would be skipped. Change it in System Settings → Battery."
            default: break
            }
        }
        if case .startCalibration = action, let why = calibrationBlocker {
            return "As things stand this would be skipped: \(why.lowercasedFirst)."
        }
        // Top up and discharge pass the same check as their buttons: where the feature can't be used
        // here, a run is skipped (not logged as run).
        switch action {
        case .pauseCharging:
            return canUse(.pauseCharging) ? "Charging stays paused \(Self.pauseLasts)."
                : "As things stand this would be skipped: \(unavailableReason(.pauseCharging).full.lowercasedFirst)."
        case .topUp where !canUse(.topUp):
            return "As things stand this would be skipped: \(unavailableReason(.topUp).full.lowercasedFirst)."
        case .dischargeTo where !canUse(.discharge):
            return "As things stand this would be skipped: \(unavailableReason(.discharge).full.lowercasedFirst)."
        default: break
        }
        let needs: FeatureID?
        switch action {
        case .setChargeLimit: needs = .chargeLimit
        case .pauseCharging: needs = .pauseCharging
        case .startCalibration: needs = .calibration
        case .topUp: needs = .topUp
        case .dischargeTo: needs = .discharge
        case .lowPowerMode: needs = .lowPowerMode
        }
        if let needs, !isUsable(needs) {
            let state = feature(needs).map { $0.state.displayTitle.lowercased() } ?? "unavailable"
            return "This Mac can't carry this out as things stand (\(state)): it would be logged as run but not enforced."
        }
        return nil
    }

    func addTask(_ t: ScheduledTask) { tasks.append(t); save() }
    func deleteTask(_ id: UUID) { tasks.removeAll { $0.id == id }; save() }
    func setTask(_ id: UUID, enabled: Bool) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].enabled = enabled
        save()
    }

    // MARK: URL scheme (usable from Shortcuts' "Open URL")

    /// Asks before a link changes anything. Set by tests; nil in the app, which shows an alert.
    var confirmLink: ((String) -> Bool)?

    /// What a `plateau://` link would do, in words, or nil when it runs without asking: one that only
    /// puts things back to normal (stop with no calibration running, resume, keep awake off), or keeps the Mac
    /// awake for a set time.
    /// `limitRange`: the limits that can be set (`limitInputRange`), so the question names the limit that
    /// will really be set (UX r3 R3-4, UI r4 m11). `byMacOS`: macOS's Charge Limit takes it.
    /// `calibrating`: a calibration is running, which `stop` would end.
    static func linkDescription(_ parts: [String], limitRange: ClosedRange<Int>? = nil, step: Int = 1, byMacOS: Bool = false,
                                calibrating: Bool = false) -> String? {
        let value = parts.count > 1 ? Int(parts[1]) : nil
        switch parts.first ?? "" {
        case "limit":
            return value.map { v in
                guard let range = limitRange else { return "Set the charge limit to \(v)%" }
                let set = LimitInput.snap(Double(v), range: range, step: step)
                if set == v { return "Set the charge limit to \(v)%" }
                let whose = byMacOS ? "macOS's Charge Limit" : "the limit"
                if range.contains(v) { return "Set the charge limit to \(set)% (asked for \(v)%; \(whose) goes in steps of \(step)%)" }
                return "Set the charge limit to \(set)% (asked for \(v)%; \(whose) goes from \(range.lowerBound)% to \(range.upperBound)%)"
            }
        case "discharge": return value.map { "Discharge the battery to \($0)%" }
        case "topup": return "Top up to 100%"
        case "calibrate": return "Start a calibration run (charge to 100%, discharge, charge again)"
        case "pause": return "Pause charging \(pauseLasts)"
        case "lowpower": return value == 1 ? "Turn Low Power Mode on" : "Turn Low Power Mode off"
        // Matched the way `handle` acts on them, so the same link with more after these words asks too.
        case "stop": return calibrating ? "Stop the calibration that is running (it can't be resumed)" : nil
        case "awake":
            return parts.count > 1 && parts[1] == "on" ? "Keep the Mac awake until turned off (it won't sleep when idle, on battery too)" : nil
        default: return nil
        }
    }

    /// Links can be opened by any app or web page, so one that changes charging asks first.
    /// Answers "Start calibration?" in tests and screenshots; nil in the app, which asks with an alert.
    var confirmCalibration: (() -> Bool)?

    /// The words of the question asked before a calibration starts from a button or the menu.
    static let calibrationQuestion = "Start calibration?"
    static let calibrationExplanation = "Plateau charges to 100%, runs the battery down to 10%, charges to 100% again, then returns to your limit. It takes several hours and adds a full charge cycle of wear. Keep the Mac plugged in throughout."

    /// Calibration from a button or the right-click menu: hours long and a full cycle of wear, so it's
    /// confirmed first. (A link asks its own question; a scheduled run was set up on purpose.)
    func startCalibrationAfterConfirming() {
        if let why = calibrationBlocker { say("Calibration didn't start: \(why.lowercasedFirst)."); return }
        let yes: Bool
        if let confirmCalibration { yes = confirmCalibration() }
        else if hooks != nil { yes = false }                 // tests that don't answer get "no"
        else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = Self.calibrationQuestion
            alert.informativeText = Self.calibrationExplanation
            alert.addButton(withTitle: "Start")
            alert.addButton(withTitle: "Cancel")
            yes = alert.runModal() == .alertFirstButtonReturn
        }
        if yes { startCalibration() }
    }

    /// The question a link asks, as plain values. The alert is built from this and nothing else, so a
    /// test can read the question without a window on screen.
    struct LinkQuestion: Equatable {
        var title: String
        var text: String
        /// In the alert's order. The first one allows the link.
        var buttons: [String]
        /// The button Return presses.
        var defaultButton: String
        /// The key a button answers to: Return for the default one, none for any other. Set on every
        /// button, because an alert left to itself gives Return to the first one.
        func key(for button: String) -> String { button == defaultButton ? "\r" : "" }
    }

    /// Cancel is the default: a link can arrive while you're typing, and Return must never allow it.
    static func linkQuestion(_ what: String) -> LinkQuestion {
        LinkQuestion(title: "\(what)?", text: "Another app or a web page opened a Plateau link asking for this.",
                     buttons: ["Allow", "Cancel"], defaultButton: "Cancel")
    }

    private func confirmed(_ what: String) -> Bool {
        if let confirmLink { return confirmLink(what) }
        guard hooks == nil else { return false }          // tests that don't answer get "no"
        NSApp.activate(ignoringOtherApps: true)
        let question = Self.linkQuestion(what)
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.text
        for title in question.buttons { alert.addButton(withTitle: title).keyEquivalent = question.key(for: title) }
        return alert.runModal() == .alertFirstButtonReturn
    }

    func handle(url: URL) {
        guard url.scheme == "plateau" else { return }
        let parts = [url.host ?? ""] + url.pathComponents.filter { $0 != "/" }
        let value = parts.count > 1 ? Int(parts[1]) : nil
        // A limit that can't be changed here is said at once, not after asking (UI r4 m11).
        if parts[0] == "limit", let why = limitChangeBlocked { say(why); return }
        if parts[0] == "pause" {
            if controller.pausedAt != nil { return }
            if let why = pauseBlocker?.full { sayPauseRefused(why); return }
        }
        if let what = Self.linkDescription(parts, limitRange: limitInputRange, step: limitInputStep, byMacOS: canSetMacOSLimit,
                                           calibrating: controller.calibration != nil), !confirmed(what) {
            say("Link not followed: \(Self.shortLink(url))")
            return
        }
        switch parts[0] {
        case "limit":
            // UX r1 M13: asked, then nothing changed, with no word. Say why instead.
            if let why = limitChangeBlocked { say(why) } else if let v = value { setLimit(v) }
        // The same checks as the buttons: a link can't start what the button wouldn't.
        case "discharge":
            guard let v = value else { break }
            if let why = startDischarge(to: v) { say("Discharge didn't start: \(why.lowercasedFirst).") }
        case "topup":
            if let why = startTopUp() { say("Top up didn't start: \(why.lowercasedFirst).") }
        case "calibrate": startCalibration()
        case "pause": if let why = startPause() { sayPauseRefused(why) }
        case "resume": stopPause()
        case "stop": stopDischarge(); controller.stopTopUp(); stopCalibration()
        case "lowpower": setLowPowerMode(value == 1)
        case "awake":
            let arg = parts.count > 1 ? parts[1] : ""
            if arg == "off" { sleepControl.stop() }
            else if arg == "on" { sleepControl.start(.untilTurnedOff, now: currentDate()) }
            else if let d = value.flatMap(SleepControl.Duration.init(minutes:)) { sleepControl.start(d, now: currentDate()) }
            else { say("Keep-awake links take 30, 60, 180, on or off: \(Self.shortLink(url))") }
        default: say("Unknown link: \(Self.shortLink(url))")
        }
    }

    /// A link as echoed in a message: at most 60 characters, so a long one can't fill the window (UI r5 minor 1).
    nonisolated static func shortLink(_ url: URL, limit: Int = 60) -> String {
        let text = url.absoluteString
        return text.count <= limit ? text : String(text.prefix(limit - 1)) + "\u{2026}"
    }

    // MARK: Persistence

    fileprivate struct Stored: Codable {
        var settings: ChargeSettings
        var controller: ChargeController
        var tasks: [ScheduledTask]
        var taskLog: [ScheduleLogEntry]
        var catchUpMissed: Bool
        var updateInterval: Double
        /// Kept so an older Plateau can still read the file; `menuBarStyle` supersedes it.
        var showPercentInMenuBar: Bool
        var menuBarStyle: MenuBarStyle
        var popoverLayout: PopoverLayout
        var simulation: Bool
        var simSpeed: Double
        var lowPowerRules: LowPowerRules
        /// Optional so state saved by an older Plateau still loads.
        var lastReportedLimit: ReportedLimit?
        var notificationSettings: NotificationSettings?
        var notificationPlanner: NotificationPlanner?
        /// Nil while at the defaults (so state saved before the rules existed, and state that never
        /// changed them, encode as before).
        var energyModeRules: EnergyModeRules?
        /// True while Plateau has set the charger's Energy Mode to High; nil otherwise (so older state
        /// and state that never used it encode as before).
        var energyModeSetHigh: Bool?
        /// What the battery had before the low-battery rule's Low Power, while that's still to put back;
        /// nil otherwise (so older state and state that never used it encode as before).
        var lowRuleBatteryBefore: EnergyMode?
        /// True once the first-launch helper offer was answered (or a helper was found); nil before.
        var helperPromptAnswered: Bool?
        /// 1 from 2026-12-20. Absent in state saved before then.
        var schema: Int?
        static let currentSchema = 1
    }

    /// Where the saved state is copied when some of it couldn't be read (a task or log entry from
    /// another version), before the next save replaces it.
    static let unreadableStateKey = "plateau.state.unreadable"

    private var historyURL: URL? {
        if let dir = storageOverride?.historyDirectory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("history.json")
        }
        guard defaults != nil, let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent(launchMode == .simulationOnly ? "Plateau/Simulation" : "Plateau", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    private var isLoading = false

    private func load() {
        isLoading = true
        defer { isLoading = false }
        if let d = defaults?.data(forKey: "plateau.state"), let s = try? JSONDecoder().decode(Stored.self, from: d) {
            // Entries that didn't decode were dropped one by one; keep the original for inspection.
            if Self.droppedEntries(in: d, tasks: s.tasks.count, log: s.taskLog.count) { defaults?.set(d, forKey: Self.unreadableStateKey) }
            settings = s.settings
            controller = s.controller
            controller.sleepPending = false
            controller.endHolds(now: currentDate())   // a pause ends with Plateau, also with a crash; its limit goes back
            tasks = s.tasks
            taskLog = s.taskLog
            catchUpMissed = s.catchUpMissed
            updateInterval = s.updateInterval
            menuBarStyle = s.menuBarStyle
            popoverLayout = s.popoverLayout
            simulation = s.simulation
            simSpeed = s.simSpeed
            lowPowerRules = s.lowPowerRules
            lastReportedLimit = s.lastReportedLimit
            notificationSettings = s.notificationSettings ?? NotificationSettings()
            notificationPlanner = s.notificationPlanner ?? NotificationPlanner()
            energyModeRules = s.energyModeRules ?? EnergyModeRules()
            energyModeSetHigh = s.energyModeSetHigh ?? false
            lowRuleBatteryBefore = s.lowRuleBatteryBefore
            helperPromptAnswered = s.helperPromptAnswered ?? false
        }
        if let url = historyURL, let d = try? Data(contentsOf: url), let h = try? JSONDecoder().decode(BatteryHistory.self, from: d) {
            realHistory = h
        }
    }

    func save() {
        guard !isLoading, let defaults else { return }
        let s = Stored(settings: settings, controller: controller, tasks: tasks, taskLog: taskLog, catchUpMissed: catchUpMissed,
                       updateInterval: updateInterval,
                       showPercentInMenuBar: menuBarStyle == .iconAndPercent || menuBarStyle == .percentOnly,
                       menuBarStyle: menuBarStyle, popoverLayout: popoverLayout, simulation: simulation, simSpeed: simSpeed,
                       lowPowerRules: lowPowerRules, lastReportedLimit: lastReportedLimit,
                       notificationSettings: notificationSettings, notificationPlanner: notificationPlanner,
                       energyModeRules: energyModeRules == EnergyModeRules() ? nil : energyModeRules,
                       energyModeSetHigh: energyModeSetHigh ? true : nil,
                       lowRuleBatteryBefore: lowRuleBatteryBefore,
                       helperPromptAnswered: helperPromptAnswered ? true : nil,
                       schema: Stored.currentSchema)
        if let d = try? JSONEncoder().encode(s) { defaults.set(d, forKey: "plateau.state") }
    }

    func persist() {
        save()
        lastPersist = currentDate()
        if let url = historyURL, let d = try? JSONEncoder().encode(realHistory) { try? d.write(to: url, options: .atomic) }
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

/// Field-by-field decoding of the saved state: one field that no longer decodes (an older or newer
/// version's shape) falls back to its default instead of discarding every saved setting and task.
extension AppModel.Stored {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        settings = field(.settings, ChargeSettings())
        controller = field(.controller, ChargeController())
        // Entry by entry: one task or log line from another version is dropped, not the whole schedule.
        tasks = ((try? c.decodeIfPresent(LossyArray<ScheduledTask>.self, forKey: .tasks)) ?? nil)?.items ?? []
        taskLog = ((try? c.decodeIfPresent(LossyArray<ScheduleLogEntry>.self, forKey: .taskLog)) ?? nil)?.items ?? []
        catchUpMissed = field(.catchUpMissed, false)
        updateInterval = field(.updateInterval, 5.0)
        showPercentInMenuBar = field(.showPercentInMenuBar, true)
        menuBarStyle = field(.menuBarStyle, MenuBarStyle.migrated(showPercent: showPercentInMenuBar))
        popoverLayout = field(.popoverLayout, PopoverLayout())
        simulation = field(.simulation, false)
        simSpeed = field(.simSpeed, 60.0)
        lowPowerRules = field(.lowPowerRules, LowPowerRules())
        lastReportedLimit = (try? c.decodeIfPresent(AppModel.ReportedLimit.self, forKey: .lastReportedLimit)) ?? nil
        notificationSettings = (try? c.decodeIfPresent(NotificationSettings.self, forKey: .notificationSettings)) ?? nil
        notificationPlanner = (try? c.decodeIfPresent(NotificationPlanner.self, forKey: .notificationPlanner)) ?? nil
        energyModeRules = (try? c.decodeIfPresent(EnergyModeRules.self, forKey: .energyModeRules)) ?? nil
        energyModeSetHigh = (try? c.decodeIfPresent(Bool.self, forKey: .energyModeSetHigh)) ?? nil
        lowRuleBatteryBefore = (try? c.decodeIfPresent(EnergyMode.self, forKey: .lowRuleBatteryBefore)) ?? nil
        helperPromptAnswered = (try? c.decodeIfPresent(Bool.self, forKey: .helperPromptAnswered)) ?? nil
        schema = (try? c.decodeIfPresent(Int.self, forKey: .schema)) ?? nil
    }
}

extension AppModel {
    /// True when the saved JSON holds more tasks or log entries than were decoded.
    static func droppedEntries(in data: Data, tasks: Int, log: Int) -> Bool {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return ((raw["tasks"] as? [Any])?.count ?? 0) > tasks || ((raw["taskLog"] as? [Any])?.count ?? 0) > log
    }
}

/// Decodes the elements that it can and skips the rest.
struct LossyArray<Element: Decodable>: Decodable {
    var items: [Element] = []
    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let item = try? c.decode(Element.self) { items.append(item) } else { _ = try c.decode(Skip.self) }
        }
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
    /// Names keep their capital ("Plateau can't…", UI r6 minor 11).
    var lowercasedFirst: String {
        ["Plateau", "macOS"].contains { hasPrefix($0) } ? self : prefix(1).lowercased() + dropFirst()
    }
}
