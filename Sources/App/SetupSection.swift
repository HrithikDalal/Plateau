import SwiftUI

/// Hardware & Safety → "Setting up on this Mac": each check the helper runs, what a pass of it turns on,
/// its state, and what the person can do about it. Shown before the helper is installed too, so the
/// page says what installing it leads to.
struct SetupSection: View {
    /// Moves VoiceOver to a check's row when a tile or badge leads here.
    var voiceOverRow: AccessibilityFocusState<String?>.Binding? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.plateauRenderAsNormalMode) private var asNormal

    var body: some View {
        PageSection(title: "Setting up on this Mac") {
            if let setup = model.setup {
                Text("Plateau checks each feature on this Mac when it can and switches on the ones that pass. A check undoes what it changed when it ends, and you can stop it while it runs.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(SetupFeature.allCases, id: \.self) { f in
                    row(f, setup: setup)
                    Hairline()
                }
            } else if model.helperShownConnected {
                Text("This helper doesn't check features by itself yet. Update the helper above.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Once the helper is installed, Plateau runs these checks on this Mac by itself and switches on each feature whose check passes. A check undoes what it changed when it ends.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(SetupFeature.allCases, id: \.self) { f in
                    rowLayout(f, words: f == .macOSChargeLimit && model.macOSLimitOff ? SetupRow.chargeLimitOffWaiting : SetupRow.beforeHelper) {
                        batterySettingsButton(f)
                    }
                    Hairline()
                }
            }
        }
    }

    @ViewBuilder private func row(_ f: SetupFeature, setup: SetupStatus) -> some View {
        let s = setup.state(f) ?? SetupFeatureState(feature: f, consented: false)
        let now = model.currentDate()
        let waiting = model.setupWaiting(for: f)
        let words = SetupRow.words(s, running: setup.running, waiting: waiting, now: now,
                                   on: allows(f))
        rowLayout(f, words: words) {
            HStack(spacing: Space.s) {
                if waiting == SetupRow.chargeLimitOffWaiting { batterySettingsButton(f) }
                actions(f, s, setup: setup)
            }
        }
    }

    /// Whether the helper's policy has this check's features on. A render drawn as normal mode has no
    /// helper to ask, so a pass there counts as on, as it would with the helper.
    private func allows(_ f: SetupFeature) -> Bool { model.policy.allows(f) || (asNormal && model.simulation) }

    /// Name, what it turns on and its state on the left; what can be done on the right.
    private func rowLayout<Actions: View>(_ f: SetupFeature, words: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SetupRow.title(f)).font(TypeScale.heading)
                    .voiceOverLands(voiceOverRow, on: DashboardNavigation.setupID(f))
                Text(SetupRow.turnsOn(f)).font(TypeScale.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Text(words).font(TypeScale.caption).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.m)
            actions()
        }
        .padding(.vertical, Space.xs)
        .background {
            if DashboardNavigation.shared.highlightedFeature == DashboardNavigation.setupID(f) {
                RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.plateau.opacity(0.12)).padding(.horizontal, -Space.s)
            }
        }
        .accessibilityElement(children: .contain)
        .id(DashboardNavigation.setupID(f))
    }

    /// The limit's check needs macOS's Charge Limit on; System Settings is where it's turned on.
    @ViewBuilder private func batterySettingsButton(_ f: SetupFeature) -> some View {
        if f == .macOSChargeLimit, model.macOSLimitOff {
            Button("Battery Settings…") { model.openBatterySettings() }.plateauButton(.secondary, tint: Theme.plateau)
                .fixedSize()
                .help(AppModel.batterySettingsHelp)
        }
    }

    /// Every row has the same few buttons, so VoiceOver hears which feature each one is for.
    @ViewBuilder private func actions(_ f: SetupFeature, _ s: SetupFeatureState, setup: SetupStatus) -> some View {
        let r = s.record
        if setup.running?.feature == f {
            Button("Stop") { model.stopCheck() }.plateauButton(.secondary)
                .accessibilityLabel("Stop checking \(SetupRow.title(f))")
        } else if setup.running == nil, s.consented {
            if r?.switchedOffByYou == true
                || (r?.stillCounts(stamp: AppModel.machineStamp) == true && !allows(f)) {
                Button("Check and switch on") { model.requestCheck(f) }.plateauButton(.secondary)
                    .accessibilityLabel("Check and switch on \(SetupRow.title(f))")
            } else if r?.stillCounts(stamp: AppModel.machineStamp) == true, allows(f) {
                Button("Switch off") { model.switchOff(f) }.plateauButton(.quiet)
                    .help(SetupRow.switchOffHelp(f))
                    .accessibilityLabel("Switch off \(SetupRow.title(f))")
            } else if r?.result == .failed || (r?.result == .stopped && r?.detail == CheckRecord.stoppedByYou) {
                Button("Check again") { model.requestCheck(f) }.plateauButton(.secondary)
                    .accessibilityLabel("Check again: \(SetupRow.title(f))")
            }
        }
    }
}

/// The popover's line while a check runs, in the mode banner's place.
struct SetupBannerView: View {
    @Environment(AppModel.self) private var model
    let feature: SetupFeature

    var body: some View {
        HStack(spacing: Space.s) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(SetupBanner.text(feature)).font(TypeScale.heading).foregroundStyle(Theme.ink(Theme.sky))
                .fixedSize(horizontal: false, vertical: true)   // wraps rather than cut "on this Mac" off
            Spacer(minLength: Space.s)
            Button("Stop") { model.stopCheck() }.plateauButton(.secondary, tint: Theme.sky)
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZStack {
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.surfaceFill)
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.sky.opacity(0.10))
        })
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.line(Theme.sky, 0.75), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
