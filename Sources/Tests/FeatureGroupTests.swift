import Foundation
import Testing

/// Hardware & Safety's grouping (designer #13): each state's meaning and any line every row shares are
/// said once, above the group.
@Suite("Hardware & Safety groups")
struct FeatureGroupTests {
    let features: [FeatureStatus] = [
        FeatureStatus(name: "Battery monitoring", state: .works, detail: "Reads it.", technical: "IOKit"),
        FeatureStatus(name: "Power flow", state: .approximate, detail: "Estimated.", technical: "PSTR"),
        FeatureStatus(name: "Discharge / automatic discharge", state: .needsHelper, detail: "Has the switch.", technical: "SMC key CHIE"),
        FeatureStatus(name: "Charge limit", state: .needsHelper, detail: "Has the switch.", technical: "SMC key CHTE"),
        FeatureStatus(name: "Sailing mode", state: .unsupported, detail: "Needs a pause.", technical: "No key"),
        FeatureStatus(name: "Top Up", state: .unsupported, detail: "Nothing to lift.", technical: "No key"),
        FeatureStatus(name: "Prevent sleep until limit", state: .unsupported, detail: "Only with a limit.", label: "Not needed here"),
        FeatureStatus(name: "Control while asleep / powered off", state: .unsupported, detail: "Nothing runs.", label: "Not possible"),
        FeatureStatus(name: "Apps using significant energy", state: .notImplemented, detail: "No public way."),
    ]

    @Test func groupsComeInOrderAndEveryFeatureAppearsOnce() {
        let g = FeatureGrouping.groups(features, simulated: false)
        #expect(g.map(\.title) == ["Works here", "Needs the helper", "No verified way here", "Not possible or not needed", "Not implemented"])
        #expect(g.flatMap(\.rows).map(\.name).sorted() == features.map(\.name).sorted())
    }

    @Test func hiddenRowsAreLeftOut() {
        let g = FeatureGrouping.groups(features + [FeatureStatus(name: "Stop charging when sleeping", state: .unsupported,
                                                                 detail: "Nothing to do here.", hidden: true)], simulated: false)
        #expect(!g.flatMap(\.rows).map(\.name).contains("Stop charging when sleeping"))
    }

    @Test func aSharedExplanationAndKeyLineAreSaidOnce() {
        let g = FeatureGrouping.groups(features, simulated: false)
        let helper = g[1]
        #expect(helper.caption == "Has the switch.", "every row says it, so the group does")
        #expect(helper.rows.allSatisfy { $0.detail == nil })
        #expect(helper.rows.map(\.technical) == ["SMC key CHIE", "SMC key CHTE"], "different keys stay on their rows")
        let none = g[2]
        #expect(none.sharedTechnical == "No key")
        #expect(none.rows.allSatisfy { $0.technical == nil })
        #expect(none.rows.map(\.detail) == ["Needs a pause.", "Nothing to lift."], "different reasons stay on their rows")
    }

    @Test func aBadgeOnlyWhereTheRowDiffersFromItsGroup() {
        let g = FeatureGrouping.groups(features, simulated: false)
        #expect(g[0].rows.map(\.badge) == [nil, "Approximate"])
        let notPossible = g[3]
        #expect(notPossible.rows.map(\.badge) == ["Not needed here", nil])
    }

    @Test func aSingleRowKeepsItsOwnWords() {
        let g = FeatureGrouping.groups(features, simulated: false)
        let last = g[4]
        #expect(last.rows.first?.detail == "No public way.")
        #expect(last.caption != "No public way.")
    }

    @Test func inTheSimulatorWhatWorksIsSimulatedAndSaysNothingAboutThisMac() {
        let g = FeatureGrouping.groups(features, simulated: true)
        #expect(g.first?.title == "Simulated" && g.first?.simulated == true)
        #expect(g.first?.rows.allSatisfy { $0.detail == nil && $0.technical == nil && $0.badge == nil } == true)
        #expect(!g.contains { $0.title == "Works here" })
    }

    @Test func screenNamesAreUsed() {
        let g = FeatureGrouping.groups(features, simulated: false, names: ["Top Up": "Top up"])
        #expect(g.flatMap(\.rows).first { $0.name == "Top Up" }?.title == "Top up")
    }
}
