import Foundation
import Testing

/// Hardware & Safety's grouping (designer #13): each state's meaning and any line every row shares are
/// said once, above the group. UX audit #5: what's waiting for setup is one group, and key lines live
/// under Technical details, not on the rows.
@Suite("Hardware & Safety groups")
struct FeatureGroupTests {
    let features: [FeatureStatus] = [
        FeatureStatus(id: .batteryMonitoring, state: .works, detail: "Reads it.", technical: "IOKit"),
        FeatureStatus(id: .powerFlow, state: .approximate, detail: "Estimated.", technical: "PSTR"),
        FeatureStatus(id: .discharge, state: .needsHelper, detail: "Has the switch.", technical: "SMC key CHIE"),
        FeatureStatus(id: .chargeLimit, state: .needsHelper, detail: "Has the switch.", technical: "macOS's Charge Limit"),
        FeatureStatus(id: .heatProtection, state: .unsupported, detail: "Needs a pause.", technical: "No key"),
        FeatureStatus(id: .topUp, state: .unsupported, detail: "Nothing to lift.", technical: "No key"),
        FeatureStatus(id: .highPowerRules, state: .unsupported, detail: "Only with a limit.", label: "Not needed here"),
        FeatureStatus(id: .hardwarePercentage, state: .unsupported, detail: "Nothing runs.", label: "Not possible"),
        FeatureStatus(id: .appEnergy, state: .notImplemented, detail: "No public way."),
    ]

    @Test func groupsComeInOrderAndEveryFeatureAppearsOnce() {
        let g = FeatureGrouping.groups(features, simulated: false)
        #expect(g.map(\.title) == ["Works here", "Waiting for setup", "Not possible here", "Not implemented"])
        #expect(g.flatMap(\.rows).map(\.name).sorted() == features.map(\.name).sorted())
    }

    @Test func hiddenRowsAreLeftOut() {
        let g = FeatureGrouping.groups(features + [FeatureStatus(id: .calibration, state: .unsupported,
                                                                 detail: "Nothing to do here.", hidden: true)], simulated: false)
        #expect(!g.flatMap(\.rows).map(\.name).contains("Calibration"))
    }

    @Test func aSharedExplanationIsSaidOnce() {
        let g = FeatureGrouping.groups(features, simulated: false)
        let waiting = g[1]
        #expect(waiting.caption == "Has the switch.", "every row says it, so the group does")
        #expect(waiting.rows.allSatisfy { $0.detail == nil })
        #expect(waiting.badge == "Needs helper" && waiting.rows.allSatisfy { $0.badge == nil }, "the shared badge is said once")
        let none = g[2]
        #expect(none.rows.map(\.detail) == ["Needs a pause.", "Nothing to lift.", "Only with a limit.", "Nothing runs."],
                "different reasons stay on their rows")
    }

    @Test func aBadgeOnlyWhereTheRowDiffersFromItsGroup() {
        let g = FeatureGrouping.groups(features, simulated: false)
        #expect(g[0].rows.map(\.badge) == [nil, "Approximate"])
        let notPossible = g[2]
        #expect(notPossible.rows.map(\.badge) == [nil, nil, "Not needed here", "Not possible"])
    }

    /// Rows waiting for different things each say what they wait for; there's no shared badge then.
    @Test func waitingRowsSayWhatEachWaitsFor() {
        let rows = [FeatureStatus(id: .discharge, state: .writeDisabled, detail: "Runs from the battery.", label: "Waiting for charger check"),
                    FeatureStatus(id: .topUp, state: .writeDisabled, detail: "Lifts the limit.", label: "Didn't pass"),
                    FeatureStatus(id: .highPowerRules, state: .writeDisabled, detail: "Sets High Power.", label: "Waiting for Energy Mode check")]
        let g = FeatureGrouping.groups(rows, simulated: false)
        #expect(g.map(\.title) == ["Waiting for setup"])
        #expect(g[0].badge == nil)
        #expect(g[0].rows.map(\.badge) == ["Waiting for charger check", "Didn't pass", "Waiting for Energy Mode check"])
        #expect(!g[0].caption.contains("safety guide"))
    }

    @Test func everythingWaitingForTheHelperSaysSoOnceAndWhatHappensNext() {
        let rows = [FeatureStatus(id: .discharge, state: .needsHelper, detail: "Runs from the battery."),
                    FeatureStatus(id: .topUp, state: .needsHelper, detail: "Lifts the limit.")]
        let g = FeatureGrouping.groups(rows, simulated: false)
        #expect(g[0].badge == "Needs helper" && g[0].state == .needsHelper)
        #expect(g[0].caption.contains("Once it's installed, Plateau checks each of these on this Mac by itself"))
        #expect(g[0].rows.map(\.detail) == ["Runs from the battery.", "Lifts the limit."])
    }

    @Test func aSingleRowKeepsItsOwnWords() {
        let g = FeatureGrouping.groups(features, simulated: false)
        let last = g[3]
        #expect(last.rows.first?.detail == "No public way.")
        #expect(last.caption != "No public way.")
    }

    @Test func inTheSimulatorWhatWorksIsSimulatedAndSaysNothingAboutThisMac() {
        let g = FeatureGrouping.groups(features, simulated: true)
        #expect(g.first?.title == "Simulated" && g.first?.simulated == true)
        #expect(g.first?.rows.allSatisfy { $0.detail == nil && $0.badge == nil } == true)
        #expect(!g.contains { $0.title == "Works here" })
    }

    /// The simulator's other groups don't speak for this Mac either.
    @Test func inTheSimulatorTheOtherCaptionsDontSpeakForThisMac() {
        let sim = FeatureGrouping.groups([FeatureStatus(id: .powerBreakdown, state: .writeDisabled, detail: "a"),
                                          FeatureStatus(id: .discharge, state: .writeDisabled, detail: "b"),
                                          FeatureStatus(id: .highPowerRules, state: .unsupported, detail: "c")], simulated: true)
        #expect(sim.allSatisfy { !$0.caption.contains("this Mac") || $0.caption.contains("Open Plateau normally") },
                "\(sim.map(\.caption))")
        #expect(sim.first { $0.state == .unsupported }?.badge == "Not in the simulator")
    }

    @Test func screenNamesAreUsed() {
        let g = FeatureGrouping.groups(features, simulated: false, names: ["Top Up": "Top up"])
        #expect(g.flatMap(\.rows).first { $0.name == "Top Up" }?.title == "Top up")
    }
}
