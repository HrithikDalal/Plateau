import AppKit
import SwiftUI

/// The Helper section's controls on Hardware & Safety: the helper's state, one button for what to do
/// next, and the last action's result with its follow-ups. Takes plain values, so the snapshot
/// renderer can draw every state without a real helper.
struct HelperSetupControls: View {
    let state: HelperSetupState
    let running: HelperAction?
    let result: HelperActionResult?
    /// Why installing, updating or removing can't start now.
    let blocker: String?
    /// Why starting can't (a running task doesn't block it).
    let startBlocker: String?
    let perform: (HelperAction) -> Void
    /// Moves VoiceOver to the helper's state when a badge or notice leads here.
    var voiceOverRow: AccessibilityFocusState<String?>.Binding? = nil

    static let issueURL = URL(string: "https://github.com/HrithikDalal/Plateau/issues/new")!

    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _confirmRemove = State<HelperAction?>(initialValue: nil)
    private var confirmRemove: HelperAction? {
        get { _confirmRemove.wrappedValue }
        nonmutating set { _confirmRemove.wrappedValue = newValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Label(statusLine, systemImage: "lock.shield").font(TypeScale.body)
                .voiceOverLands(voiceOverRow, on: DashboardNavigation.helperID)
            // While an action runs, its own words say what happens next.
            if running == nil, let explainer {
                Text(explainer).font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            if state != .unused {
                if let running {
                    working(running)
                } else {
                    buttons
                    if let blocker = blocker ?? startBlocker {
                        Text(blocker).font(TypeScale.caption).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // "Installed and running, now testing" isn't so for an account the helper doesn't answer.
                if let result, running == nil, state != .notAdmin || result.isProblem { resultView(result) }
            }
        }
        .alert(confirmingAnyway ? "Remove Plateau's helper anyway?" : "Remove Plateau's helper?",
               isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("Remove", role: .destructive) {
                if let action = confirmRemove { perform(action) }
                confirmRemove = nil
            }
            if confirmRemove?.forgets == false {
                Button("Remove and forget the checks", role: .destructive) {
                    perform(.remove(acceptLeftovers: confirmingAnyway, forget: true))
                    confirmRemove = nil
                }
            }
            Button("Cancel", role: .cancel) { confirmRemove = nil }
        } message: {
            Text((confirmingAnyway
                 ? "First the charger comes back on if Plateau switched it off. Then the helper is removed, and macOS's Charge Limit stays as it is now. "
                 : "First the charger comes back on if Plateau switched it off, and macOS's Charge Limit goes back to what it was before Plateau changed it. Then the helper is removed. ")
                 + "Low Power Mode and Energy Mode stay as they are. "
                 + "Your Plateau settings and history stay, and so do your checks' results, so installing again switches the same features back on. Remove and forget the checks to start over.")
        }
    }

    /// The confirmation is for removing although macOS's limit couldn't be put back.
    private var confirmingAnyway: Bool { if case .remove(true, _)? = confirmRemove { return true } else { return false } }

    private var statusLine: String {
        switch state {
        case .unused: return "Not used by the simulator"
        case .notInstalled: return "Not installed"
        case .running: return "Installed and running"
        case .differentCode: return "Installed, from a different version of Plateau"
        case .notAdmin: return "Installed, but not for this account"
        case .stopped: return "Installed, but stopped"
        }
    }

    /// What installing gives and what follows, where the person decides.
    private var explainer: String? {
        switch state {
        case .notInstalled: return Self.whatItDoes
        case .stopped: return "While it's stopped, Plateau only reads the battery. Start it to switch its features back on."
        case .notAdmin: return HelperClient.adminsOnly + " Plateau only reads the battery here. Use it from an administrator account."
        case .differentCode: return "Update it so it matches this copy of Plateau. Until then, some or all of its features may be off."
        case .running, .unused: return nil
        }
    }

    static let whatItDoes = "Plateau's helper lets Plateau change things on this Mac: macOS's Charge Limit, Top up, Pause charging, Discharge, Calibration, Heat protection and Energy Mode. Installing it asks for your password once. Then Plateau checks each feature on this Mac by itself and switches on the ones that pass. Your charge limit works right away."

    @ViewBuilder private var buttons: some View {
        HStack(spacing: Space.s) {
            switch state {
            case .notInstalled:
                Button("Install helper…") { perform(.install) }.plateauButton(.primary).disabled(blocker != nil)
            case .differentCode:
                Button("Update helper…") { perform(.update) }.plateauButton(.primary).disabled(blocker != nil)
                removeButton
            case .stopped:
                Button("Start helper…") { perform(.start) }.plateauButton(.primary).disabled(startBlocker != nil)
                removeButton
            case .running, .notAdmin:
                removeButton
            case .unused:
                EmptyView()
            }
        }
    }

    private var removeButton: some View {
        Button("Remove helper") { confirmRemove = .remove(acceptLeftovers: false) }.plateauButton(.secondary)
            .disabled(blocker != nil)
    }

    private func working(_ action: HelperAction) -> some View {
        HStack(alignment: .top, spacing: Space.s) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(AppModel.adminRequest(for: action).prompt).font(TypeScale.body)
                Text("macOS asks for your password next. Its dialog warns that Apple couldn't check the script: that's expected for an app shared without an Apple Developer ID. This can take up to a minute.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func resultView(_ result: HelperActionResult) -> some View {
        if result.isProblem {
            WarningBox(lines: [result.text], color: Theme.ochre, symbol: "exclamationmark.triangle")
            if let details = result.details, !details.isEmpty {
                DisclosureGroup("Details") {
                    Text(details).font(TypeScale.code).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                .font(TypeScale.caption)
            }
        } else {
            Text(result.text).font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        // A stopped helper already has its own Start button above.
        let offers = result.offers.filter { !(state == .stopped && $0 == .start) }
        if !offers.isEmpty || result.offersIssueLink {
            HStack(spacing: Space.s) {
                ForEach(Array(offers.enumerated()), id: \.offset) { _, offer in
                    Group {
                        switch offer {
                        case .start:
                            Button("Start the helper again") { perform(.start) }.plateauButton(.secondary)
                                .disabled(startBlocker != nil)
                        case .remove(acceptLeftovers: true, _):
                            Button("Remove anyway") { confirmRemove = offer }.plateauButton(.secondary)
                                .disabled(blocker != nil)
                        default:
                            EmptyView()
                        }
                    }
                }
                if result.offersIssueLink {
                    Button("Report this on GitHub") { NSWorkspace.shared.open(Self.issueURL) }.plateauButton(.quiet)
                }
            }
        }
    }
}
