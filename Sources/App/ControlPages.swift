import SwiftUI

struct ChargeControlPage: View {
    @Environment(AppModel.self) private var model
    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _dischargeTarget = State<Int>(initialValue: 60)
    private var dischargeTarget: Int { get { _dischargeTarget.wrappedValue } nonmutating set { _dischargeTarget.wrappedValue = newValue } }

    private func f(_ id: FeatureID) -> FeatureStatus? { model.feature(id) }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Limit") {
                SettingRow(title: "Charge limit",
                           detail: model.limitSwitchedOff
                               ? "macOS's Charge Limit is off, so the battery charges to 100%. Charge to Full Now switches it off, and so does 100% in System Settings. Choose a limit here to switch it on again."
                               : model.canSetMacOSLimit
                               ? "Plateau sets macOS's own Charge Limit, from \(LimitInput.macOSRange.lowerBound)% to 100%. macOS keeps it, also when Plateau is closed, and lets the battery rest a little under it. System Settings goes no lower than 80%, so moving its slider replaces a lower limit."
                               : model.limitHeldByMacOS
                               ? "macOS's own Charge Limit is holding \(model.limitInForce)%, also when Plateau is closed, and Plateau plans around it. " + model.limitChangeHint
                               : model.nothingHoldsALimit
                               ? AppModel.turnOnChargeLimit
                               : !model.realCapabilities
                               ? "While plugged in, charging stops here and the Mac runs from the charger. Between 50% and 80% is gentlest on the battery."
                               // macOS's limit not read yet: don't promise that charging stops.
                               : "macOS's own Charge Limit sets where charging stops on this Mac. Plateau hasn't read it yet; it reads it again with the charger connected.",
                           feature: f(.chargeLimit), disableWhenUnavailable: false) {
                    if model.canSetMacOSLimit {
                        HStack(spacing: Space.s) {
                            if model.canUndoLimitChange {
                                Button("Undo Plateau's change") { model.restoreMacOSLimit() }.plateauButton(.secondary, tint: Theme.plateau)
                                    .fixedSize()
                                    .help("Sets macOS's Charge Limit back to your earlier one, from outside Plateau")
                            }
                            Slider(value: Binding(get: { Double(model.limitInForce) },
                                                  set: { model.setLimit(LimitInput.snap($0, range: LimitInput.macOSRange, step: 5)) }),
                                   in: Double(LimitInput.macOSRange.lowerBound)...Double(LimitInput.macOSRange.upperBound)) { Text("Charge limit") }
                                .labelsHidden().frame(width: 130)
                            Text("\(model.limitInForce)%").font(TypeScale.smallValue).frame(width: 40, alignment: .trailing)
                        }
                    } else if model.limitHeldByMacOS || model.nothingHoldsALimit {
                        // Read-only: set in System Settings, where macOS's Charge Limit lives.
                        HStack(spacing: Space.s) {
                            Text(model.nothingHoldsALimit ? "Off" : "\(model.limitInForce)%").font(TypeScale.smallValue)
                            Button("Battery Settings…") { model.openBatterySettings() }.plateauButton(.secondary, tint: Theme.plateau)
                        }
                    } else if !model.limitControlEditable {
                        // Nothing Plateau may change holds a limit yet: the value, no control that does nothing.
                        Text("\(model.settings.chargeLimit)%").font(TypeScale.smallValue)
                    } else {
                        HStack(spacing: Space.s) {
                            Slider(value: Binding(get: { Double(model.settings.chargeLimit) }, set: { model.setLimit(Int($0.rounded())) }),
                                   in: Double(ChargeSettings.limitRange.lowerBound)...Double(ChargeSettings.limitRange.upperBound)) { Text("Charge limit") }
                                .labelsHidden().frame(width: 170)
                                // No `step`: on macOS a stepped slider draws a row of tick marks under the track.
                            Text("\(model.settings.chargeLimit)%").font(TypeScale.smallValue).frame(width: 40, alignment: .trailing)
                        }
                    }
                }
                Hairline()
                SettingRow(title: model.pauseTitle, detail: model.pauseDetail, feature: f(.pauseCharging)) {
                    let why = model.controller.pausedAt == nil ? model.pauseBlocker : nil
                    HStack(spacing: Space.s) {
                        if let why, model.canUse(.pauseCharging) { BlockerCaption(text: why.short) }
                        PauseButton(blocker: why) { model.togglePause() }
                    }
                }
            }

            PageSection(title: "Discharge") {
                SettingRow(title: "Automatic discharge", detail: "When the battery is above the limit while plugged in, run from the battery until it reaches the limit.",
                           feature: f(.discharge)) {
                    Toggle("Automatic discharge", isOn: Binding(get: { model.shownOn(model.settings.automaticDischarge, feature: .discharge) },
                                                                set: { model.settings.automaticDischarge = $0 }))
                        .labelsHidden().toggleStyle(.switch)
                }
                Hairline()
                SettingRow(title: "Discharge now", detail: "Run from the battery while plugged in until it reaches the target, then switch back to the charger.",
                           feature: f(.discharge)) {
                    HStack(spacing: Space.s) {
                        Text("To \(dischargeTarget)%").font(TypeScale.smallValue)
                        Stepper("Discharge target", value: _dischargeTarget.projectedValue, in: ChargeController.minimumDischargeTarget...95, step: 5).labelsHidden()
                        if model.controller.manualDischargeTarget != nil {
                            Button("Stop discharge") { model.stopDischarge() }.plateauButton(.secondary, tint: Theme.ochre)
                        } else {
                            // The same blockers as the popover's tile, with the reason beside the button, not
                            // a silent dashed button.
                            let why = model.dischargeBlocker(to: dischargeTarget)
                            // The row's chip already names a feature-level reason ("Needs helper"); the
                            // caption is for the moment's reason only ("Battery at 58%", "Plug in first").
                            if let why, model.canUse(.discharge) { BlockerCaption(text: why.short) }
                            Button("Discharge") {
                                if let why = model.startDischarge(to: dischargeTarget) { model.say("Discharge didn't start: \(why.lowercasedFirst).") }
                            }
                                .plateauButton(.secondary, tint: Theme.ochre)
                                .disabled(why != nil)
                                .help(why?.full ?? "Run from the battery to \(dischargeTarget)%")
                                // Heard with hints off, as on the tiles; the caption is then hidden.
                                .accessibilityValue(why?.short ?? "")
                        }
                    }
                }
                Hairline()
                SettingRow(title: "Top up", detail: model.realCapabilities
                           ? "Charge to 100% once, before a trip for example. Plateau lifts macOS's Charge Limit to 100% and puts your limit back when you unplug or stop it."
                           : "Charge to 100% once, before a trip for example. Ends when you unplug.", feature: f(.topUp)) {
                    let why = model.controller.topUpActive ? nil : model.topUpBlocker
                    HStack(spacing: Space.s) {
                        if let why, model.canUse(.topUp) { BlockerCaption(text: why.short) }
                        Button(model.controller.topUpActive ? "Stop top up" : "Top up") { model.toggleTopUp() }
                            .plateauButton(.secondary, tint: Theme.meadow)
                            .disabled(why != nil)
                            .help(why?.full ?? "Charge to 100% once")
                            .accessibilityValue(why?.short ?? "")
                    }
                }
            }

            PageSection(title: "Heat") {
                SettingRow(title: "Heat protection",
                           detail: model.heatDetail,
                           feature: f(.heatProtection)) {
                    HStack(spacing: Space.s) {
                        let heatOn = model.shownOn(model.settings.heatProtectionEnabled, feature: .heatProtection)
                        Text(String(format: "%.0f °C", model.settings.maxTemperatureC)).font(TypeScale.smallValue)
                            .foregroundStyle(heatOn ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Theme.muted))
                        Stepper("Heat threshold", value: $model.settings.maxTemperatureC, in: ChargeSettings.temperatureBounds, step: 1).labelsHidden()
                            .disabled(!heatOn)
                        Toggle("Heat protection", isOn: Binding(get: { heatOn }, set: { model.settings.heatProtectionEnabled = $0 }))
                            .labelsHidden().toggleStyle(.switch)
                    }
                }
            }
        }
    }
}

struct CalibrationPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.plateauRenderAsNormalMode) private var asNormal

    var body: some View {
        let run = model.controller.calibration
        // Why it can't start, said once, with the way on: no badge beside the button then.
        let notice = model.calibrationNotice(helper: model.helperSetupShown(asNormal: asNormal))
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Progress", accessory: {
                HStack(spacing: Space.s) {
                    if model.canUse(.calibration) { FeatureBadge(status: model.feature(.calibration)) }
                    if run != nil {
                        Button("Stop calibration") { model.stopCalibration() }.plateauButton(.secondary, tint: Theme.dusk)
                    } else {
                        Button("Calibrate…") { model.startCalibrationAfterConfirming() }
                            .plateauButton(.primary, tint: Theme.dusk)
                            .disabled(model.calibrationBlocker != nil)
                            .help(model.calibrationBlocker?.full ?? "")
                    }
                }
            }) {
                Surface(padding: Space.xl) {
                    HStack(alignment: .top, spacing: 0) {
                        // A real sequence, so the steps are numbered.
                        ForEach(CalibrationRun.Phase.allCases.filter { $0 != .done }, id: \.self) { phase in
                            phaseStep(phase, current: run?.phase)
                            if phase != .returnToLimit {
                                Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1).frame(maxWidth: .infinity).padding(.top, 16)
                            }
                        }
                    }
                }
                if let run {
                    Text("This step started at \(run.phaseStartedAt.formatted(date: .omitted, time: .shortened)).")
                        .font(TypeScale.caption).foregroundStyle(Theme.muted)
                    Text("Calibration started \(formatDateTime(run.startedAt)).")
                        .font(TypeScale.caption).foregroundStyle(Theme.muted)
                    if model.calibrationWaitsForCharger {
                        NoticeBox(lines: ["The Mac is unplugged. This step goes on when you plug in the charger."])
                    } else if run.isStalled(now: Date()) {
                        NoticeBox(lines: ["No progress for 4 hours. If macOS's Charge Limit, Optimized Charging or another battery app stops charging at 80%, this step can't finish. Turn it off or stop calibration."])
                    }
                } else if let done = model.controller.lastCalibrationCompleted {
                    Label("Last finished \(formatDateTime(done))", systemImage: "checkmark.circle")
                        .font(TypeScale.caption).foregroundStyle(Theme.ink(Theme.meadow))
                } else {
                    Text("Keep the Mac plugged in throughout. A full run takes several hours.")
                        .font(TypeScale.caption).foregroundStyle(Theme.muted)
                }
                if let notice {
                    NoticeBox(lines: [notice.text], action: notice.action.map { action in
                        (title: notice.actionTitle ?? "", run: {
                            switch action {
                            case .showHelper: openDashboard(openWindow, page: .hardware, helper: true)
                            case .batterySettings: model.openBatterySettings()
                            }
                        })
                    })
                }
            }

            PageSection(title: "While calibrating") {
                VStack(alignment: .leading, spacing: Space.s) {
                    bullet("Heat protection pauses until it finishes.")
                    bullet("The two discharge steps run from the battery while still plugged in.")
                    bullet("A charge step ends only when the battery reports full and stops taking current, not just when it shows 100%.")
                    bullet("The low point is \(model.settings.calibrationLowPercent)%. If the Mac sleeps, the battery charges meanwhile and discharging starts again on wake, so keep the lid open.")
                }
            }
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            // Dusk only while calibration can run here: a colour stands for a state Plateau can reach.
            Circle().fill(model.canUse(.calibration) ? Theme.dusk : Theme.slate).frame(width: 5, height: 5).offset(y: -2)
            Text(text).font(TypeScale.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func phaseStep(_ phase: CalibrationRun.Phase, current: CalibrationRun.Phase?) -> some View {
        let state: Int = {
            guard let current else { return 0 }
            return phase.rawValue < current.rawValue ? 2 : (phase == current ? 1 : 0)
        }()
        return VStack(spacing: Space.s) {
            ZStack {
                if state == 0 {
                    Circle().strokeBorder(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                } else {
                    Circle().fill(Theme.dusk.opacity(state == 1 ? 0.18 : 1))
                }
                if state == 2 {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(phase.rawValue + 1)").font(TypeScale.smallValue)
                        .foregroundStyle(state == 1 ? AnyShapeStyle(Theme.ink(Theme.dusk)) : AnyShapeStyle(Theme.muted))
                }
            }
            .frame(width: 32, height: 32)
            Text(phase.title).font(TypeScale.caption.weight(state == 1 ? .semibold : .regular))
                .foregroundStyle(state == 0 ? AnyShapeStyle(Theme.muted) : AnyShapeStyle(Color.primary))
                .multilineTextAlignment(.center).frame(width: 100, height: 32, alignment: .top)
        }
        // One element per step: "Step 2 of 4, Discharge to low, in progress".
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Spoken.step(phase.rawValue + 1, of: CalibrationRun.Phase.allCases.count - 1, phase.title,
                                        state: state == 2 ? "done" : state == 1 ? "in progress" : nil))
    }
}

/// The short reason beside a button that can't be used right now ("Plug in first").
struct BlockerCaption: View {
    let text: String
    var body: some View {
        Text(text).font(TypeScale.footnote).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
            .accessibilityHidden(true)   // the button carries it as its value
    }
}

/// Pause or Resume, the same in the menu-bar window and on Charge Control.
struct PauseButton: View {
    @Environment(AppModel.self) private var model
    var blocker: (full: String, short: String)?
    /// While blocked, the button is the reason instead, and a click runs `action`, which opens the row that
    /// says more (as on the tiles).
    var explains = false
    let action: () -> Void

    var body: some View {
        let paused = model.controller.pausedAt != nil
        Group {
            if explains, let blocker {
                Button(action: action) {
                    Text("\(Text(blocker.short))\u{00A0}\(Image(systemName: "chevron.forward"))")
                        .font(TypeScale.footnote).foregroundStyle(Theme.muted)
                        .padding(.horizontal, Space.s).padding(.vertical, Space.xs)
                        .background(DisabledAwareBackground(enabled: false, fill: .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(TileButtonStyle())
                .help(blocker.full + ". Click for Hardware & Safety.")
            } else {
                Button(paused ? "Resume" : "Pause", action: action)
                    .plateauButton(.secondary, tint: Theme.plateau)
                    .disabled(blocker != nil)
                    .help(blocker?.full ?? (paused ? "Charge again, up to your limit" : "Stop charging \(AppModel.pauseLasts)"))
            }
        }
        .fixedSize()
        .accessibilityLabel(paused ? "Resume charging" : explains ? "Pause charging, unavailable" : "Pause charging")
        .accessibilityValue(blocker?.short ?? model.pauseHint ?? "")
    }
}
