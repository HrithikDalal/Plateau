import Foundation

/// Hardware & Safety's list, grouped by what a feature's state means here, so each meaning (and a
/// reason or key line every row in a group shares) is said once, above the group, not on every row.
struct FeatureGroup: Equatable, Identifiable {
    struct Row: Equatable, Identifiable {
        var id: String { name }
        /// The feature's key in the matrix (scroll target and link).
        var name: String
        /// Its name on screen.
        var title: String
        /// A badge for a row whose state differs from the group's plain one ("Approximate"); nil otherwise.
        var badge: String?
        var badgeState: FeatureState?
        /// Its own explanation; nil when the group's caption already says it.
        var detail: String?
        /// Its own key or mechanism line; nil when the group states it once.
        var technical: String?
    }

    var id: String { title }
    var title: String
    /// Drives the group's badge colour, symbol and solid or dashed edge.
    var state: FeatureState
    /// The badge words (the group's title is a heading; the badge is the state the rows share).
    var badge: String
    var simulated: Bool = false
    var caption: String
    /// A technical line every row shares, shown once.
    var sharedTechnical: String?
    var rows: [Row]
}

enum FeatureGrouping {
    /// The order groups appear in: what works first, then what could work with a step from you, then
    /// what can't, then what isn't built.
    private enum Kind: Int, CaseIterable {
        case simulated, works, offUntilChecked, needsHelper, noVerifiedWay, notPossible, notImplemented
    }

    private static func kind(_ f: FeatureStatus, simulated: Bool) -> Kind {
        switch f.state {
        case .works, .approximate, .byMacOS: return simulated ? .simulated : .works
        case .writeDisabled: return .offUntilChecked
        case .needsHelper: return .needsHelper
        // A feature with words of its own ("Not possible", "Not needed here") isn't "no verified way":
        // nothing better could be found for it.
        case .unsupported: return f.label == nil ? .noVerifiedWay : .notPossible
        case .notImplemented: return .notImplemented
        }
    }

    private static func heading(_ k: Kind) -> (title: String, state: FeatureState, badge: String, caption: String) {
        switch k {
        case .simulated:
            return ("Simulated", .works, "Simulated",
                    "These run against a pretend battery, so they say nothing about this Mac. Open Plateau normally to see its real status.")
        case .works:
            return ("Works here", .works, "Works",
                    "Does its job on this Mac. Approximate means an estimate from what the Mac reports; Held by macOS means macOS's own setting does it.")
        case .offUntilChecked:
            return ("Off until checked", .writeDisabled, FeatureState.writeDisabled.displayTitle,
                    "Might work here, but stays off until it has passed a check on this Mac and been allowed.")
        case .needsHelper:
            return ("Needs the helper", .needsHelper, FeatureState.needsHelper.displayTitle,
                    "Needs Plateau's helper, then a passing check on this Mac before it's allowed. The safety guide, below, has the steps.")
        case .noVerifiedWay:
            return ("No verified way here", .unsupported, FeatureState.unsupported.displayTitle,
                    "Plateau has no documented, checked way to do this on this Mac, though other software may still manage it.")
        case .notPossible:
            return ("Not possible or not needed", .unsupported, "Not possible",
                    "Either nothing can do it on this Mac, or something else already covers it. Each row says which.")
        case .notImplemented:
            return ("Not implemented", .notImplemented, FeatureState.notImplemented.displayTitle,
                    "Plateau doesn't do this.")
        }
    }

    /// `names`: on-screen names by matrix key, so a feature is called one thing everywhere.
    static func groups(_ features: [FeatureStatus], simulated: Bool, names: [String: String] = [:]) -> [FeatureGroup] {
        let byKind = Dictionary(grouping: features.filter { !$0.hidden }) { kind($0, simulated: simulated) }
        return Kind.allCases.compactMap { k -> FeatureGroup? in
            guard let members = byKind[k], !members.isEmpty else { return nil }
            let h = heading(k)
            // Said once when every row says the same; a single row keeps its own (there's nothing to share).
            let details = Set(members.map(\.detail))
            let shareDetail = members.count > 1 && details.count == 1
            let techs = Set(members.map { $0.technical ?? "" })
            let shareTech = members.count > 1 && techs.count == 1 && !(members[0].technical ?? "").isEmpty
            let rows = members.map { f -> FeatureGroup.Row in
                // A badge only where the row's words differ from the group's.
                let badge: String? = {
                    if k == .simulated { return nil }
                    return f.title == h.badge ? nil : f.title
                }()
                return FeatureGroup.Row(name: f.name, title: names[f.name] ?? f.name,
                                        badge: badge, badgeState: badge == nil ? nil : f.state,
                                        // The simulator's rows describe a pretend battery: their real-Mac
                                        // explanations would mislead.
                                        detail: k == .simulated || shareDetail ? nil : f.detail,
                                        technical: k == .simulated || shareTech ? nil : f.technical)
            }
            return FeatureGroup(title: h.title, state: h.state, badge: h.badge, simulated: k == .simulated,
                                caption: shareDetail ? members[0].detail : h.caption,
                                sharedTechnical: shareTech ? members[0].technical : nil, rows: rows)
        }
    }
}
