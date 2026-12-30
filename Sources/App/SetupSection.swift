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
                Text("Plateau checks each feature on this Mac when it can and switches on the ones that pass. macOS's Charge Limit works right away and is confirmed as you use it. A check undoes what it changed when it ends, and you can stop it while it runs.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(SetupFeature.allCases, id: \.self) { f in
                    row(f, setup: setup)
                    Hairline()
                }
            } else if model.helperShownConnected {
                Text("This helper doesn't check features by itself yet. Update the helper above.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Once the helper is installed, Plateau runs these checks on this Mac by itself and switches on each feature whose check passes. macOS's Charge Limit works right away and is confirmed as you use it. A check undoes what it changed when it ends.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(SetupFeature.allCases, id: \.self) { f in
                    rowLayout(f, words: f == .macOSChargeLimit ? SetupRow.limitBeforeHelper : SetupRow.beforeHelper) {}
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
                                   on: allows(f), trial: trial(f), overdue: model.limitTrialOverdue,
                                   checkNow: trial(f) == nil ? nil : model.setupWait(for: f)?.checkNowWords)
        rowLayout(f, words: words) {
            HStack(spacing: Space.s) {
                if waiting == SetupRow.chargeLimitOffWaiting, trial(f) == nil { batterySettingsButton(f) }
                actions(f, s, setup: setup)
            }
        }
    }

    /// Whether the helper's policy has this check's features on. A render drawn as normal mode has no
    /// helper to ask, so a pass there counts as on, as it would with the helper.
    private func allows(_ f: SetupFeature) -> Bool { model.policy.allows(f) || (asNormal && model.simulation) }

    private func trial(_ f: SetupFeature) -> WritePolicy.Trial? { f == .macOSChargeLimit ? model.limitTrial : nil }

    /// Name, what it turns on and its state on the left; what can be done on the right.
    private func rowLayout<Actions: View>(_ f: SetupFeature, words: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SetupRow.title(f)).font(TypeScale.heading)
                    .voiceOverLands(voiceOverRow, on: DashboardNavigation.setupID(f))
                Text(SetupRow.turnsOn(f, noHighPower: model.hasNoHighPower)).font(TypeScale.caption)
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
        } else if setup.running == nil, s.consented, trial(f) != nil, r?.result != .restoring {
            Button("Check now") { model.requestCheck(f) }.plateauButton(.secondary)
                .disabled(model.setupWait(for: f) != nil)
                .help(SetupRow.checkNowHelp)
                .accessibilityLabel("Check \(SetupRow.title(f)) now")
            Button("Switch off") { model.switchOff(f) }.plateauButton(.quiet)
                .help(SetupRow.switchOffHelp(f))
                .accessibilityLabel("Switch off \(SetupRow.title(f))")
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
        case .adapterControl: return words + " Keep the charger connected."
        case .macOSChargeLimit: return words + " Keep the charger connected. Your limit goes up by \(SetupScheduler.raiseBy) points until it ends."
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
    var inPopover = false
    /// The popover may have shorter words than the list and the timing.
    private var short: String? { inPopover ? notice.popoverWords : nil }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: notice.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink(Theme.slate))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title).font(TypeScale.heading).foregroundStyle(Theme.ink(Theme.slate))
                    Text(notice.message).font(TypeScale.caption).fixedSize(horizontal: false, vertical: true)
                }
                switch notice.action {
                case .batterySettings?:
                    Button("Battery Settings…") { model.openBatterySettings() }.plateauButton(notice.stepDone ? .secondary : .primary)
                        .fixedSize()
                        .help(AppModel.batterySettingsHelp)
                case .checkAgain?, .checkNow?, nil: EmptyView()
                }
                if !notice.needs.isEmpty, short == nil {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("What the check needs").font(TypeScale.label).foregroundStyle(Theme.muted)
                        ForEach(notice.needs, id: \.text) { need in row(need) }
                    }
                }
                // Under the list, which says why while it can't run yet.
                switch notice.action {
                case .checkAgain(let f)?: checkButton("Check again", f)
                case .checkNow(let f)?: checkButton("Check now", f)
                case .batterySettings?, nil: EmptyView()
                }
                Text(short ?? notice.timing).font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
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

    private func checkButton(_ title: String, _ f: SetupFeature) -> some View {
        Button(title) { model.requestCheck(f) }.plateauButton(.primary)
            .fixedSize()
            .disabled(notice.needs.contains { !$0.met })
            .accessibilityLabel("\(title): \(SetupRow.title(f))")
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

/// macOS's Charge Limit works and is being confirmed in ordinary use (`LimitTrialNote`): one quiet line in
/// the popover, and the same with **Check now** on the dashboard for whoever would rather not wait.
struct LimitTrialBanner: View {
    @Environment(AppModel.self) private var model
    let note: LimitTrialNote
    var offersCheck: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: note.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink(Theme.slate))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(note.title).font(TypeScale.heading).foregroundStyle(Theme.ink(Theme.slate))
                Text(note.message).font(TypeScale.caption).fixedSize(horizontal: false, vertical: true)
                if offersCheck, let waits = note.checkNowWaits {
                    Text(waits).font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Space.s)
            if offersCheck {
                Button("Check now") { model.requestCheck(.macOSChargeLimit) }.plateauButton(.secondary)
                    .fixedSize()
                    .disabled(note.checkNowWaits != nil)
                    .help(SetupRow.checkNowHelp)
                    .accessibilityLabel("Check \(SetupRow.title(.macOSChargeLimit)) now")
            }
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.surfaceFill))
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.line(Theme.slate, 0.75), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
