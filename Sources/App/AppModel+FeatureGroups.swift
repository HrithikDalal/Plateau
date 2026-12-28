import Foundation

/// Hardware & Safety's list, grouped by what a feature's state means here, so each meaning (and a
/// reason every row in a group shares) is said once, above the group, not on every row. Key names and
/// commands aren't here: the page keeps them under Technical details.
struct FeatureGroup: Equatable, Identifiable {
    struct Row: Equatable, Identifiable {
        var id: String { name }
        /// The feature's key in the matrix (scroll target and link).
        var name: String
        /// Its name on screen.
        var title: String
        /// A badge for a row whose state differs from the group's ("Approximate", "Waiting for charger
        /// check"); nil when the group's badge already says it.
        var badge: String?
        var badgeState: FeatureState?
        /// Its own explanation; nil when the group's caption already says it.
        var detail: String?
    }

    var id: String { title }
    var title: String
    /// Drives the group's badge colour, symbol and solid or dashed edge.
    var state: FeatureState
    /// The badge every row shares, said once; nil when the rows differ and each shows its own.
    var badge: String?
    var simulated: Bool = false
    var caption: String
    var rows: [Row]
}

enum FeatureGrouping {
    /// The order groups appear in: what works first, then what switches on once set up, then what this
    /// Mac can't do.
    private enum Kind: Int, CaseIterable {
        case simulated, works, waiting, notPossible
    }

    private static func kind(_ f: FeatureStatus, simulated: Bool) -> Kind {
        switch f.state {
        case .works, .approximate, .byMacOS: return simulated ? .simulated : .works
        case .writeDisabled, .needsHelper: return .waiting
        case .unsupported: return .notPossible
        }
    }

    private static func heading(_ k: Kind, simulated: Bool) -> (title: String, state: FeatureState, badge: String, caption: String) {
        switch k {
        // The simulator speaks for no Mac: what waits or can't run there says so, and where to look.
        case .waiting where simulated:
            return ("Waiting for setup", .writeDisabled, FeatureState.writeDisabled.displayTitle,
                    "These need a check on a real Mac, so they're off in the simulator. Open Plateau normally to see whether they can run here.")
        case .notPossible where simulated:
            return ("Not possible here", .unsupported, "Not in the simulator",
                    "These don't run in the simulator. Open Plateau normally to see whether they can run here. Each row says why.")
        case .simulated:
            return ("Simulated", .works, "Simulated",
                    "These run against a pretend battery, so they say nothing about this Mac. Open Plateau normally to see its real status.")
        case .works:
            return ("Works here", .works, "Works", "Does its job on this Mac now.")
        case .waiting:
            return ("Waiting for setup", .writeDisabled, FeatureState.writeDisabled.displayTitle,
                    "Each switches on by itself when its check passes on this Mac. Its label says what it's waiting for. To run a check again after it didn't pass or you switched it off, use its button above, under Setting up on this Mac.")
        case .notPossible:
            return ("Not possible here", .unsupported, FeatureState.unsupported.displayTitle,
                    "This Mac doesn't have what these need. Each row says what's missing.")
        }
    }

    /// The waiting group's caption when every row waits for the same thing.
    private static func waitingCaption(_ badge: String) -> String? {
        switch badge {
        case FeatureState.needsHelper.displayTitle:
            return "Needs Plateau's helper. Once it's installed, Plateau checks each of these on this Mac by itself and switches it on when its check passes."
        default:
            return nil
        }
    }

    /// `names`: on-screen names by matrix key, so a feature is called one thing everywhere.
    static func groups(_ features: [FeatureStatus], simulated: Bool, names: [String: String] = [:]) -> [FeatureGroup] {
        let byKind = Dictionary(grouping: features.filter { !$0.hidden }) { kind($0, simulated: simulated) }
        return Kind.allCases.compactMap { k -> FeatureGroup? in
            guard let members = byKind[k], !members.isEmpty else { return nil }
            let h = heading(k, simulated: simulated)
            // The waiting group's rows wait for different things: a badge is said once only when they all
            // share it ("Needs helper"), otherwise each row shows its own.
            let titles = Set(members.map(\.title))
            let groupBadge: String? = k == .waiting ? (titles.count == 1 ? members[0].title : nil) : h.badge
            let groupState = k == .waiting && titles.count == 1 ? members[0].state : h.state
            let caption = k == .waiting && !simulated ? (groupBadge.flatMap(waitingCaption) ?? h.caption) : h.caption
            // Said once when every row says the same; a single row keeps its own (there's nothing to share).
            let details = Set(members.map(\.detail))
            let shareDetail = members.count > 1 && details.count == 1
            let rows = members.map { f -> FeatureGroup.Row in
                // A badge only where the row's words differ from the group's.
                let badge: String? = k == .simulated || f.title == groupBadge ? nil : f.title
                return FeatureGroup.Row(name: f.name, title: names[f.name] ?? f.name,
                                        badge: badge, badgeState: badge == nil ? nil : f.state,
                                        // The simulator's rows describe a pretend battery: their real-Mac
                                        // explanations would mislead.
                                        detail: k == .simulated || shareDetail ? nil : f.detail)
            }
            return FeatureGroup(title: h.title, state: groupState, badge: groupBadge, simulated: k == .simulated,
                                caption: shareDetail ? members[0].detail : caption, rows: rows)
        }
    }
}

/// What a feature that a setup check switches on is waiting for, from the helper's setup status.
/// The feature matrix (AppCore) knows only the helper and its policy; this says which check, and how it went, so a
/// badge, a tile and a refusal can say what will switch the feature on.
enum FeatureWait: Equatable {
    /// Plateau's helper isn't installed or isn't answering.
    case helper
    /// The helper has no setup checks, or wasn't given this one at install.
    case updateHelper
    /// macOS's Charge Limit is off in System Settings: nothing holds a limit and there's nothing to check.
    case chargeLimitOff
    /// Its check hasn't passed on this Mac yet; Plateau runs it by itself.
    case check(SetupFeature)
    case checking(SetupFeature)
    case failed(SetupFeature)
    /// The person switched it off on Hardware & Safety.
    case switchedOff(SetupFeature)
    /// It's off and its check doesn't run again by itself: the person stopped it, or it passed but the
    /// helper's policy has it off.
    case checkAgain(SetupFeature)

    /// nil for a feature that works, or that no check can switch on.
    static func of(_ f: FeatureStatus, setup: SetupStatus?, policy: WritePolicy, macOSLimitOff: Bool,
                   stamp: String) -> FeatureWait? {
        guard let check = f.waitsFor ?? f.id.setupCheck, f.state == .needsHelper || f.state == .writeDisabled else { return nil }
        // With the helper there the limit works at once, and can be set over none (`WritePolicy.Trial`).
        if f.state == .needsHelper { return .helper }
        // Where the limit's check has to run first, it waits for System Settings: until Charge Limit is on,
        // macOS holds no limit, and the check has nothing to change.
        if check == .macOSChargeLimit, macOSLimitOff, !policy.macOSChargeLimit { return .chargeLimitOff }
        // No status yet (just connected): its check is what it waits for.
        guard let setup else { return .check(check) }
        guard let s = setup.state(check), s.consented else { return .updateHelper }
        if setup.running?.feature == check { return .checking(check) }
        guard let r = s.record else { return .check(check) }
        if r.switchedOffByYou { return .switchedOff(check) }
        if r.result == .failed { return .failed(check) }
        if r.result != .restoring, !SetupScheduler.needsCheck(r, stamp: stamp) { return .checkAgain(check) }
        return .check(check)
    }

    /// For a badge or a tile.
    func short(_ id: FeatureID) -> String {
        switch self {
        case .helper: return "Needs helper"
        case .updateHelper: return "Update helper"
        case .chargeLimitOff: return id == .topUp ? "No limit to lift" : "Turn on Charge Limit"
        case .check(let f): return "Waiting for \(f.badgeName) check"
        case .checking: return "Checking"
        case .failed: return "Didn't pass"
        case .switchedOff: return "Switched off"
        case .checkAgain: return "Check it again"
        }
    }

    /// One sentence, without its full stop (callers add it, or join it into a longer one).
    func full(_ id: FeatureID) -> String {
        switch self {
        case .helper: return "Needs Plateau's helper, which isn't installed or isn't answering"
        case .updateHelper: return "Plateau's helper needs updating before it can check this on this Mac"
        case .chargeLimitOff:
            return id == .topUp ? "macOS's Charge Limit is off, so the Mac already charges to 100%"
                : "macOS's Charge Limit is off. Turn it on in System Settings → Battery → Charging, at 90% or lower"
        case .check(let f): return "Waiting for the \(f.checkName) check on this Mac"
        case .checking(let f): return "Plateau is checking the \(f.checkName) on this Mac now"
        case .failed(let f): return "The \(f.checkName) check didn't pass on this Mac"
        case .switchedOff(let f): return "You switched off the \(f.checkName) on Hardware & Safety"
        case .checkAgain(let f): return "Off until the \(f.checkName) check runs again: start it on Hardware & Safety"
        }
    }

    /// The setup check its badge leads to on Hardware & Safety; nil for the Helper section.
    var setupRow: SetupFeature? {
        switch self {
        case .helper, .updateHelper: return nil
        case .chargeLimitOff: return .macOSChargeLimit
        case .check(let f), .checking(let f), .failed(let f), .switchedOff(let f), .checkAgain(let f): return f
        }
    }
}

extension SetupFeature {
    /// The check's name in a badge: "Waiting for charger check".
    var badgeName: String {
        switch self {
        case .adapterControl: return "charger"
        case .macOSChargeLimit: return "limit"
        case .powerMode: return "Energy Mode"
        case .powerMetrics: return "power"
        }
    }

    /// The check's name in a sentence: "the charger switch check".
    var checkName: String {
        switch self {
        case .adapterControl: return "charger switch"
        case .macOSChargeLimit: return "macOS Charge Limit"
        case .powerMode: return "Energy Mode"
        case .powerMetrics: return "power by component"
        }
    }
}

extension AppModel {
    /// macOS reports no Charge Limit set, read on the charger: its silence on battery doesn't count (the
    /// tracker keeps the last report through it), nor does a limit not read yet. The renderer's preview
    /// with no pretend limit is that Mac.
    var macOSLimitOff: Bool {
        if previewProbe != nil { return previewMacOSLimit == nil && !previewMacOSLimitWritable }
        return !simulation && systemLimit?.reading == SystemChargeLimit.Reading.none
    }

    /// Plateau's limit control does something: Plateau sets macOS's Charge Limit, or the simulator holds
    /// its pretend battery. Anywhere else nothing would hold the value, so the control is read-only.
    var limitControlEditable: Bool { canSetMacOSLimit || !realCapabilities }

    /// macOS's Charge Limit is off and Plateau can't set one: nothing stops the charge at a limit on this
    /// Mac until it's turned on in System Settings.
    var nothingHoldsALimit: Bool { realCapabilities && macOSLimitOff && !canSetMacOSLimit }

    /// The helper as the screens count it. The renderer's preview has none, unless it pretends one: a
    /// settable limit, or a setup status to show.
    var helperShownConnected: Bool {
        if previewProbe != nil { return previewMacOSLimitWritable || setup != nil }
        return helper == .connected
    }

    /// The Monitoring only banner's words while the helper runs and neither the limit nor the charger
    /// switch is on: which of the two checks wait, which didn't pass, and the person's step if macOS's
    /// Charge Limit is off. Energy Mode may well be on: this speaks of charging only.
    var chargingWaitWords: String {
        var waiting: [String] = [], failed: [String] = [], off: [String] = [], again: [String] = []
        var limitOff = false
        for (id, check) in [(FeatureID.discharge, SetupFeature.adapterControl), (.topUp, .macOSChargeLimit)] {
            switch featureWait(id) {
            case .chargeLimitOff: limitOff = true
            case .failed: failed.append(check.checkName)
            case .switchedOff: off.append(check.checkName)
            case .checkAgain: again.append(check.checkName)
            case .helper, .updateHelper, .check, .checking: waiting.append(check.checkName)
            case nil: break
            }
        }
        func names(_ n: [String]) -> String { n.joined(separator: " and ") }
        var words = ["Plateau doesn't change charging yet."]
        if !waiting.isEmpty {
            words.append("Its helper runs the \(names(waiting)) \(waiting.count == 1 ? "check" : "checks") by itself.")
        }
        if !failed.isEmpty {
            words.append("The \(names(failed)) \(failed.count == 1 ? "check" : "checks") didn't pass; you can run \(failed.count == 1 ? "it" : "them") again.")
        }
        if !again.isEmpty {
            words.append("Start the \(names(again)) \(again.count == 1 ? "check" : "checks") again on Hardware & Safety to switch \(again.count == 1 ? "it" : "them") on.")
        }
        if !off.isEmpty { words.append("You switched off the \(names(off)) on Hardware & Safety.") }
        if limitOff {
            words.append("macOS's Charge Limit is off. Turn it on in System Settings → Battery → Charging, at 90% or lower, so its check can run.")
        }
        return words.joined(separator: " ")
    }

    /// The same banner while the helper is from another version: one that still answers works and runs its checks.
    var otherVersionWords: String {
        guard helper == .connected else {
            return "Plateau's helper is from another version of Plateau, so Plateau changes nothing until it's updated."
        }
        return chargingWaitWords + " The helper is from another version of Plateau, so update it too."
    }

    /// What `id` is waiting for, or nil.
    func featureWait(_ id: FeatureID) -> FeatureWait? {
        guard let f = feature(id) else { return nil }
        return FeatureWait.of(f, setup: setup, policy: policy, macOSLimitOff: macOSLimitOff, stamp: Self.machineStamp)
    }

    /// The matrix's rows with what each one waits for in its badge, and the Charge limit's words for the
    /// state it's in. Not in the simulator, where everything works.
    func withSetupWords(_ list: [FeatureStatus]) -> [FeatureStatus] {
        guard realCapabilities else { return list }
        return list.map { f in
            // The preview's pretend helper: what needs a helper then waits for its check.
            let state: FeatureState = f.state == .needsHelper && f.id.setupCheck != nil && helperShownConnected ? .writeDisabled : f.state
            let shown = FeatureStatus(id: f.id, state: state, detail: f.detail, technical: f.technical, label: f.label, waitsFor: f.waitsFor, hidden: f.hidden)
            if f.id == .chargeLimit, f.state == .byMacOS,
               case .failed? = FeatureWait.of(FeatureStatus(id: .chargeLimit, state: .writeDisabled, detail: ""), setup: setup,
                                              policy: policy, macOSLimitOff: false, stamp: Self.machineStamp) {
                return FeatureStatus(id: f.id, state: f.state,
                                     detail: f.detail.replacingOccurrences(of: Self.canChangeOnceChecked, with: Self.checkDidntPass),
                                     technical: f.technical, label: f.label, hidden: f.hidden)
            }
            guard let wait = FeatureWait.of(shown, setup: setup, policy: policy, macOSLimitOff: macOSLimitOff, stamp: Self.machineStamp)
            else { return shown }
            var detail = f.detail
            if wait == .chargeLimitOff {
                detail = f.id == .topUp
                    ? "Lifts macOS's Charge Limit to 100% once. While Charge Limit is off in System Settings → Battery → Charging, the Mac already charges to 100%."
                    : Self.turnOnChargeLimit
            }
            return FeatureStatus(id: f.id, state: state, detail: detail, technical: f.technical,
                                 label: wait.short(f.id), hidden: f.hidden)
        }
    }

    static let canChangeOnceChecked = "Plateau can change it from here once its helper has checked it on this Mac."
    static let checkDidntPass = "Plateau's check of it didn't pass on this Mac, so change it in System Settings → Battery → Charging."
    /// What changing macOS's limit from Plateau waits for, for the Charge limit row while macOS holds it.
    var limitChangeHint: String {
        switch featureWait(.topUp) {
        case .failed?: return Self.checkDidntPass
        case .helper?: return "Plateau can change it from here once its helper is installed and has checked it."
        default: return "Plateau can change it from here once its check has passed; until then, change it in System Settings → Battery → Charging."
        }
    }

    /// The Battery Settings… button's tooltip: the pane opens, but Charge Limit is one click further in.
    static let batterySettingsHelp = "Opens System Settings → Battery. Charge Limit is behind the info button next to Charging."
    /// What to do where nothing holds a limit. Without a helper that answers, that's the helper, or System Settings.
    var limitOffWords: String {
        helperShownConnected ? Self.turnOnChargeLimit
            : "macOS's Charge Limit is off, so nothing stops the charge at a limit. Plateau can set one here once its helper is running. You can also turn it on in System Settings → Battery → Charging."
    }
    var limitOffWordsShort: String {
        helperShownConnected ? Self.turnOnChargeLimitShort
            : "Nothing holds a limit now. Plateau can set one here once its helper is running, or turn on Charge Limit in System Settings → Battery → Charging."
    }
    /// The popover's shorter form of `turnOnChargeLimit`.
    static let turnOnChargeLimitShort = "Turn on Charge Limit in System Settings → Battery → Charging, at 90% or lower, so a limit holds and Plateau's helper can check it."
    /// The instruction where macOS's Charge Limit is off and the limit's check has to pass first.
    static let turnOnChargeLimit = "macOS's Charge Limit is off, so nothing stops the charge at a limit. Turn it on in System Settings → Battery → Charging, at 90% or lower, so Plateau's helper can check it and then change it from here."
}

/// Where a click on a feature's badge or greyed tile lands on Hardware & Safety: the Helper
/// section when the helper is what's missing, the check's setup row when that check is, else the
/// feature's own row.
enum HardwareTarget: Equatable {
    case helper
    case setup(SetupFeature)
    case feature(String)
}

extension AppModel {
    func hardwareTarget(for feature: String) -> HardwareTarget {
        guard let id = FeatureID(rawValue: feature), let wait = featureWait(id) else { return .feature(feature) }
        return wait.setupRow.map { .setup($0) } ?? .helper
    }
}
