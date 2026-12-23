import Foundation

// What the Schedule, Shortcuts and Calibration pages offer on this Mac, decided here so the tests can
// check it (the pages themselves aren't compiled into the tests).

/// The actions the Schedule page's form offers, in its order.
enum ScheduleActionKind: CaseIterable, Hashable {
    case setLimit, calibrate, topUp, limitToCurrentCharge, discharge, lowPowerOn, lowPowerOff

    /// The words of `ScheduleAction.title`, without the value.
    var title: String {
        switch self {
        case .setLimit: return "Set charge limit"
        case .calibrate: return "Calibrate"
        case .topUp: return "Top up to 100%"
        case .limitToCurrentCharge: return "Set limit to the current charge"
        case .discharge: return "Discharge to"
        case .lowPowerOn: return "Turn on Low Power Mode"
        case .lowPowerOff: return "Turn off Low Power Mode"
        }
    }

    /// The kind of a saved task's action.
    init(_ action: ScheduleAction) {
        switch action {
        case .setChargeLimit: self = .setLimit
        case .startCalibration: self = .calibrate
        case .topUp: self = .topUp
        case .pauseCharging: self = .limitToCurrentCharge
        case .dischargeTo: self = .discharge
        case .lowPowerMode(let on): self = on ? .lowPowerOn : .lowPowerOff
        }
    }

    /// The form shows a percentage for it.
    var takesPercent: Bool { self == .setLimit || self == .discharge }

    func action(percent: Int) -> ScheduleAction {
        switch self {
        case .setLimit: return .setChargeLimit(percent)
        case .calibrate: return .startCalibration
        case .topUp: return .topUp
        case .limitToCurrentCharge: return .pauseCharging
        case .discharge: return .dischargeTo(percent)
        case .lowPowerOn: return .lowPowerMode(true)
        case .lowPowerOff: return .lowPowerMode(false)
        }
    }

    /// The feature a task of this kind needs to do anything.
    var feature: FeatureID {
        switch self {
        case .setLimit, .limitToCurrentCharge: return .chargeLimit
        case .calibrate: return .calibration
        case .topUp: return .topUp
        case .discharge: return .discharge
        case .lowPowerOn, .lowPowerOff: return .lowPowerMode
        }
    }
}

/// One action in the Schedule form's menu.
struct ScheduleChoice: Equatable {
    let kind: ScheduleActionKind
    /// A few words when this Mac can't do it as things stand ("needs helper"); the form's hint says more.
    let note: String?
    /// The menu item: the action, and the note in brackets.
    var label: String { note.map { "\(kind.title) (\($0))" } ?? kind.title }
}

extension AppModel {
    /// The Schedule form's actions. One this Mac can't do as things stand says so in its menu item, from
    /// the same check as its button (`canUse`); one that would always be skipped here isn't offered.
    var scheduleChoices: [ScheduleChoice] {
        ScheduleActionKind.allCases.compactMap { kind in
            if kind == .limitToCurrentCharge && !limitToCurrentChargeCanRun { return nil }
            return ScheduleChoice(kind: kind, note: scheduleNote(for: kind.action(percent: limitInForce)))
        }
    }

    /// A few words when a task with this action can't be carried out here as things stand, for the
    /// form's menu and the task's line: the feature's short reason, or that it's always skipped here.
    func scheduleNote(for action: ScheduleAction) -> String? {
        let kind = ScheduleActionKind(action)
        if kind == .limitToCurrentCharge && !limitToCurrentChargeCanRun { return "skipped on this Mac" }
        return canUse(kind.feature) ? nil : unavailableReason(kind.feature).short.lowercasedFirst
    }

    /// A scheduled "Set limit to the current charge" does something only where Plateau holds a limit of
    /// its own (the simulator). Where macOS's Charge Limit holds the battery, `perform` always skips it.
    var limitToCurrentChargeCanRun: Bool {
        !realCapabilities || (canUse(.chargeLimit) && !canSetMacOSLimit && !limitHeldByMacOS)
    }
}

/// A `plateau://` link the Shortcuts page lists, with what it does in a sentence.
struct ShortcutLink: Equatable {
    let link: String
    let summary: String
    /// The feature it needs, or nil when it only stops something or keeps the Mac awake.
    let feature: FeatureID?

    /// Every link, worded for the limits this Mac takes (`limitRange`: 80–100% where macOS's Charge
    /// Limit is Plateau's to set), so a summary never promises a limit that would be raised.
    static func all(limitRange: ClosedRange<Int>) -> [ShortcutLink] {
        let low = limitRange.lowerBound, high = limitRange.upperBound
        // macOS's Charge Limit goes in steps of 5% (`LimitInput`); Plateau's own takes any whole percent.
        let stepped = limitRange == LimitInput.macOSRange
        return [
            ShortcutLink(link: "plateau://limit/80", summary: "Sets the charge limit to 80%. Put another number at the end for another limit, from \(low)% to \(high)%\(stepped ? ", in steps of 5%" : "").", feature: .chargeLimit),
            ShortcutLink(link: "plateau://discharge/50", summary: "Runs from the battery down to 50%, then goes back to the charger.", feature: .discharge),
            ShortcutLink(link: "plateau://topup", summary: "Charges to 100% once. It ends when you unplug.", feature: .topUp),
            ShortcutLink(link: "plateau://calibrate", summary: "Starts a calibration run, which takes several hours.", feature: .calibration),
            ShortcutLink(link: "plateau://pause", summary: "Sets the charge limit to the charge right now\(stepped ? ", rounded down to a step of 5%" : ""), or to \(low)% if the charge is lower. It stays there until you change it.", feature: .chargeLimit),
            ShortcutLink(link: "plateau://stop", summary: "Stops a discharge, Top up or calibration that's running.", feature: nil),
            ShortcutLink(link: "plateau://lowpower/1", summary: "Turns Low Power Mode on for the power source in use. Put 0 at the end to turn it off.", feature: .lowPowerMode),
            ShortcutLink(link: "plateau://awake/60", summary: "Keeps the Mac awake for 60 minutes. Put 30, 180 or on (until you turn it off) at the end instead.", feature: nil),
            ShortcutLink(link: "plateau://awake/off", summary: "Lets the Mac sleep again.", feature: nil),
        ]
    }
}

extension AppModel {
    /// The Shortcuts page's links, for the limits this Mac takes: macOS's 80–100% wherever macOS holds
    /// the limit, even before Plateau may set it (the link's badge says what's missing until then).
    var shortcutLinks: [ShortcutLink] {
        ShortcutLink.all(limitRange: limitHeldByMacOS ? LimitInput.macOSRange : limitInputRange)
    }
}

/// A page's one line on why something can't start, with the way on when there is one.
struct PageNotice: Equatable {
    enum Action: Equatable {
        /// Hardware & Safety, at its Helper section (setting up on this Mac follows it).
        case showHelper
        /// System Settings → Battery.
        case batterySettings
    }
    let text: String
    var action: Action? = nil
    var actionTitle: String? = nil
}

extension AppModel {
    /// What the Calibration page says when calibration can't start, once, with the way on. Nil while a
    /// run is going or when it can start. `helper` is the Helper section's state as shown, which names
    /// the step: install, start or update.
    func calibrationNotice(helper: HelperSetupState) -> PageNotice? {
        guard controller.calibration == nil, let why = calibrationBlocker else { return nil }
        if !readingLost && !canUse(.calibration) {
            // Named as the setup list names it, the way Settings names the Energy Mode check.
            let check = "the \(SetupRow.title(.adapterControl).lowercased()) check"
            switch feature(.calibration)?.state {
            case .needsHelper?:
                // Installed once, its checks may have passed already: then only the helper is missing.
                let fresh = "Calibration needs Plateau's helper, then \(check) on this Mac."
                switch helper {
                case .notInstalled:
                    return PageNotice(text: fresh, action: .showHelper, actionTitle: "Install helper…")
                case .stopped:
                    return PageNotice(text: "Calibration needs Plateau's helper, which isn't running.", action: .showHelper, actionTitle: "Start helper…")
                case .differentCode:
                    return PageNotice(text: "Calibration needs the helper that comes with this version of Plateau.",
                                      action: .showHelper, actionTitle: "Update helper…")
                case .running, .unused:
                    return PageNotice(text: fresh, action: .showHelper, actionTitle: "Show helper")
                }
            case .writeDisabled?:
                return PageNotice(text: "Calibration waits for \(check) on this Mac.", action: .showHelper, actionTitle: "Show setup")
            default:
                return PageNotice(text: "Calibration can't run on this Mac: \(why.lowercasedFirst).")
            }
        }
        // The same order as `calibrationBlockers`: macOS's limit comes before a busy helper.
        if !readingLost && limitHeldByMacOS && !canSetMacOSLimit {
            return PageNotice(text: "Calibration can't start: \(why.lowercasedFirst).", action: .batterySettings, actionTitle: "Battery Settings…")
        }
        return PageNotice(text: "Calibration can't start: \(why.lowercasedFirst).")
    }
}
