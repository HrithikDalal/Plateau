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

/// The banner while a check runs, in the mode banner's place: which check, how long it usually takes and
/// how far it is. The setup status is read every few seconds meanwhile, so the minutes keep up.
struct SetupBannerView: View {
    @Environment(AppModel.self) private var model
    let running: RunningCheck

    private var progress: String {
        let words = SetupRow.progress(running.feature, startedAt: running.startedAt, now: model.currentDate()) + "."
        switch running.feature {
        case .adapterControl, .macOSChargeLimit: return words + " Keep the charger connected."
        case .powerMetrics, .powerMode: return words
        }
    }

    var body: some View {
        HStack(spacing: Space.s) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(SetupBanner.text(running.feature)).font(TypeScale.heading).foregroundStyle(Theme.ink(Theme.sky))
                    .fixedSize(horizontal: false, vertical: true)   // wraps rather than cut "on this Mac" off
                Text(progress).font(TypeScale.caption).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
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

/// After a macOS update, in the mode banner's place and with its look: what's off, what the check needs
/// to start with each point ticked once it's ready, then when it starts and how long it takes.
struct MacOSUpdateBanner: View {
    @Environment(AppModel.self) private var model
    let notice: MacOSUpdateNotice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: "gearshape.arrow.triangle.2.circlepath").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink(Theme.slate))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title).font(TypeScale.heading).foregroundStyle(Theme.ink(Theme.slate))
                    Text(notice.message).font(TypeScale.caption).fixedSize(horizontal: false, vertical: true)
                }
                switch notice.action {
                case .batterySettings?:
                    Button("Battery Settings…") { model.openBatterySettings() }.plateauButton(.primary)
                        .fixedSize()
                        .help(AppModel.batterySettingsHelp)
                case .checkAgain?, nil: EmptyView()
                }
                if !notice.needs.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("What the check needs").font(TypeScale.label).foregroundStyle(Theme.muted)
                        ForEach(notice.needs, id: \.text) { need in row(need) }
                    }
                }
                // Under the list, which says why while it can't run yet.
                if case .checkAgain(let f)? = notice.action {
                    Button("Check again") { model.requestCheck(f) }.plateauButton(.primary)
                        .fixedSize()
                        .disabled(notice.needs.contains { !$0.met })
                        .accessibilityLabel("Check again: \(SetupRow.title(f))")
                }
                Text(notice.timing).font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZStack {
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.surfaceFill)
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.slate.opacity(0.10))
        })
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius)
            .strokeBorder(Theme.line(Theme.slate, 0.75), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])))
        .accessibilityElement(children: .contain)
    }

    private func row(_ need: MacOSUpdateNotice.Need) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: need.met ? "checkmark.circle.fill" : "circle.dashed").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.ink(need.met ? Theme.meadow : Theme.slate))
            Text(need.text).font(TypeScale.caption).foregroundStyle(need.met ? AnyShapeStyle(Theme.muted) : AnyShapeStyle(.primary)).fixedSize(horizontal: false, vertical: true)
            if let now = need.now, !need.met {
                Text(now).font(TypeScale.caption.weight(.semibold))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(need.met ? "Ready" : "Not yet"): \(need.text)\(need.met ? "" : need.now.map { ", \($0)" } ?? "")")
    }
}
