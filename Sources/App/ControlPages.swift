import SwiftUI

struct ChargeControlPage: View {
    @Environment(AppModel.self) private var model
    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _dischargeTarget = State<Int>(initialValue: 60)
    private var dischargeTarget: Int { get { _dischargeTarget.wrappedValue } nonmutating set { _dischargeTarget.wrappedValue = newValue } }

    private func f(_ name: String) -> FeatureStatus? { model.feature(name) }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Limit") {
                SettingRow(title: "Charge limit",
                           detail: model.canSetMacOSLimit
                               ? "Plateau sets macOS's own Charge Limit, which macOS enforces even when Plateau is closed. macOS accepts 80% to 100%."
                               : model.limitHeldByMacOS
                               ? "macOS's own Charge Limit is holding \(model.limitInForce)%, and Plateau plans around it. macOS offers 80% to 100% in System Settings → Battery. Plateau has no verified way to set it yet."
                               : model.canUse("Charge limit")
                               ? "While plugged in, charging stops here and the Mac runs from the charger. Between 50% and 80% is gentlest on the battery."
                               // Nothing holds a limit here: don't promise that charging stops.
                               : "Where charging should stop. Nothing holds it on this Mac yet, so the battery charges past it; the label on this row says what's missing. Between 50% and 80% is gentlest on the battery.",
                           feature: f("Charge limit"), disableWhenUnavailable: false) {
                    if model.canSetMacOSLimit {
                        HStack(spacing: Space.s) {
                            if model.macOSLimitChangedByPlateau {
                                Button("Undo Plateau's change") { model.restoreMacOSLimit() }.plateauButton(.secondary, tint: Theme.plateau)
                                    .fixedSize()
                                    .help("Sets macOS's Charge Limit back to what it was before Plateau first changed it")
                            }
                            Slider(value: Binding(get: { Double(model.limitInForce) },
                                                  set: { model.setLimit(LimitInput.snap($0, range: LimitInput.macOSRange, step: 5)) }),
                                   in: 80...100) { Text("Charge limit") }
                                .labelsHidden().frame(width: 130)
                            Text("\(model.limitInForce)%").font(TypeScale.smallValue).frame(width: 40, alignment: .trailing)
                        }
                    } else if model.limitHeldByMacOS {
                        HStack(spacing: Space.s) {
                            Text("\(model.limitInForce)%").font(TypeScale.smallValue)
                            Button("Battery Settings…") { model.openBatterySettings() }.plateauButton(.secondary, tint: Theme.plateau)
                        }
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
                if f("Sailing mode")?.state == .byMacOS {
                    // Seen on this Mac 2026-12-22: 78–79% under an 80% limit, not charging.
                    SettingRow(title: "Sailing", detail: "Always on here: macOS's own Charge Limit lets the battery sit a little under the limit without charging again straight away. macOS decides how far.",
                               feature: f("Sailing mode")) { EmptyView() }
                } else if f("Sailing mode")?.hidden != true {
                    SettingRow(title: "Sailing", detail: model.limitHeldByMacOS
                               ? "macOS decides when charging resumes below its own limit. Reports say it waits for about a 5% drop; that hasn't been checked on this Mac."
                               : model.settings.sailingEnabled
                               ? "After reaching the limit, wait until the battery drops below \(model.settings.sailingFloor)% before charging again."
                               : "After reaching the limit, wait for a small drop before charging again, instead of topping up constantly.",
                               feature: f("Sailing mode")) {
                        HStack(spacing: Space.s) {
                            let sailingOn = model.shownOn(model.settings.sailingEnabled, feature: "Sailing mode")
                            Text("\(model.settings.sailingRange)% band").font(TypeScale.smallValue)
                                .foregroundStyle(sailingOn ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.muted))
                            Stepper("Sailing band", value: $model.settings.sailingRange, in: ChargeSettings.sailingRangeBounds).labelsHidden()
                                .disabled(!sailingOn)
                            Toggle("Sailing", isOn: Binding(get: { sailingOn }, set: { model.settings.sailingEnabled = $0 }))
                                .labelsHidden().toggleStyle(.switch)
                        }
                    }
                }
            }

            PageSection(title: "Discharge") {
                SettingRow(title: "Automatic discharge", detail: "When the battery is above the limit while plugged in, run from the battery until it reaches the limit.",
                           feature: f("Discharge / automatic discharge")) {
                    Toggle("Automatic discharge", isOn: Binding(get: { model.shownOn(model.settings.automaticDischarge, feature: "Discharge / automatic discharge") },
                                                                set: { model.settings.automaticDischarge = $0 }))
                        .labelsHidden().toggleStyle(.switch)
                }
                Hairline()
                SettingRow(title: "Discharge now", detail: "Run from the battery while plugged in until it reaches the target, then switch back to the charger.",
                           feature: f("Discharge / automatic discharge")) {
                    HStack(spacing: Space.s) {
                        Text("To \(dischargeTarget)%").font(TypeScale.smallValue)
                        Stepper("Discharge target", value: _dischargeTarget.projectedValue, in: ChargeController.minimumDischargeTarget...95, step: 5).labelsHidden()
                        if model.controller.manualDischargeTarget != nil {
                            Button("Stop discharge") { model.stopDischarge() }.plateauButton(.secondary, tint: Theme.ochre)
                        } else {
                            // The same blockers as the popover's tile, with the reason beside the button, not
                            // a silent dashed button (designer r2 minor 8, UX r1 M11).
                            let why = model.dischargeBlocker(to: dischargeTarget)
                            // The row's chip already names a feature-level reason ("Needs helper"); the
                            // caption is for the moment's reason only ("At or below 60%", "Plug in first").
                            if let why, model.canUse("Discharge / automatic discharge") { BlockerCaption(text: why.short) }
                            Button("Discharge") {
                                if let why = model.startDischarge(to: dischargeTarget) { model.say("Discharge didn't start: \(why.lowercasedFirst).") }
                            }
                                .plateauButton(.secondary, tint: Theme.ochre)
                                .disabled(why != nil)
                                .help(why?.full ?? "Run from the battery to \(dischargeTarget)%")
                                // Heard with hints off, as on the tiles (UI r4 m3); the caption is then hidden.
                                .accessibilityValue(why?.short ?? "")
                        }
                    }
                }
                Hairline()
                SettingRow(title: "Top up", detail: model.canSetMacOSLimit
                           ? "Charge to 100% once, before a trip for example. Ends when you unplug. Plateau lifts macOS's Charge Limit to 100% for it and puts yours back after; not yet tried on this Mac."
                           : "Charge to 100% once, before a trip for example. Ends when you unplug.", feature: f("Top Up")) {
                    let why = model.controller.topUpActive ? nil : model.topUpBlocker
                    HStack(spacing: Space.s) {
                        if let why, model.canUse("Top Up") { BlockerCaption(text: why.short) }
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
                           detail: (model.realCapabilities && (model.previewProbe ?? model.probe).chargeInhibit == nil
                               ? "Stop charging when the battery is warmer than the threshold, by switching the charger off: the Mac runs from the battery, never below \(ChargeController.heatChargerFloor)%. It stays stopped for at least 5 minutes, then charges for at least 5 minutes once it cools."
                               : "Stop charging when the battery is warmer than the threshold. It stays stopped for at least 5 minutes, then charges for at least 5 minutes once it cools.")
                               + (model.snapshot?.temperatureC.map { String(format: " The battery is %.1f °C now.", $0) } ?? ""),
                           feature: f("Heat protection")) {
                    HStack(spacing: Space.s) {
                        let heatOn = model.shownOn(model.settings.heatProtectionEnabled, feature: "Heat protection")
                        Text(String(format: "%.0f °C", model.settings.maxTemperatureC)).font(TypeScale.smallValue)
                            .foregroundStyle(heatOn ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Theme.muted))
                        Stepper("Heat threshold", value: $model.settings.maxTemperatureC, in: ChargeSettings.temperatureBounds, step: 1).labelsHidden()
                            .disabled(!heatOn)
                        Toggle("Heat protection", isOn: Binding(get: { heatOn }, set: { model.settings.heatProtectionEnabled = $0 }))
                            .labelsHidden().toggleStyle(.switch)
                    }
                }
            }

            PageSection(title: "Sleep and quitting") {
                if f("Stop charging when sleeping")?.hidden != true {
                    SettingRow(title: "Stop charging when sleeping", detail: "Stop charging just before the Mac sleeps, so it doesn't charge to 100% overnight.",
                               feature: f("Stop charging when sleeping")) {
                        Toggle("Stop charging when sleeping", isOn: Binding(get: { model.shownOn(model.settings.stopChargingWhenSleeping, feature: "Stop charging when sleeping") },
                                                                            set: { model.settings.stopChargingWhenSleeping = $0 }))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    Hairline()
                }
                if f("Keep limit when app is closed")?.state == .byMacOS {
                    SettingRow(title: "Keep the limit after quitting", detail: "Always on here: macOS's own Charge Limit keeps working after Plateau quits.",
                               feature: f("Keep limit when app is closed")) { EmptyView() }
                } else {
                    SettingRow(title: "Keep the limit after quitting", detail: "Charging stays paused after Plateau quits, until the Mac restarts. If Plateau had the charger switched off, it's switched back on.",
                               feature: f("Keep limit when app is closed")) {
                        Toggle("Keep the limit after quitting", isOn: Binding(get: { model.shownOn(model.settings.keepLimitWhenAppClosed, feature: "Keep limit when app is closed") },
                                                                              set: { model.settings.keepLimitWhenAppClosed = $0 }))
                            .labelsHidden().toggleStyle(.switch)
                    }
                }
            }

            PageSection(title: "MagSafe light") {
                SettingRow(title: "Show the limit", detail: "Shows the limit on the light: green at the limit, orange while charging or discharging. Off until the light's values are checked on this Mac.",
                           feature: f("MagSafe LED")) {
                    Toggle("MagSafe light", isOn: Binding(get: { model.shownOn(model.settings.magsafeIndicatesLimit, feature: "MagSafe LED") },
                                                          set: { model.settings.magsafeIndicatesLimit = $0 }))
                        .labelsHidden().toggleStyle(.switch)
                }
            }

        }
    }
}

struct CalibrationPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let run = model.controller.calibration
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Progress", accessory: {
                HStack(spacing: Space.s) {
                    FeatureBadge(status: model.feature("Calibration"))
                    if run != nil {
                        Button("Stop calibration") { model.stopCalibration() }.plateauButton(.secondary, tint: Theme.dusk)
                    } else {
                        Button("Calibrate…") { model.startCalibrationAfterConfirming() }
                            .plateauButton(.primary, tint: Theme.dusk)
                            .disabled(model.calibrationBlocker != nil)
                            .help(model.calibrationBlocker ?? "")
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
                    if run.isStalled(now: Date()) {
                        NoticeBox(lines: ["No progress for 4 hours. If macOS's Charge Limit, Optimized Charging or another battery app stops charging at 80%, this step can't finish. Turn it off or stop calibration."])
                    }
                } else if let done = model.controller.lastCalibrationCompleted {
                    Label("Last finished \(formatDateTime(done))", systemImage: "checkmark.circle")
                        .font(TypeScale.caption).foregroundStyle(Theme.ink(Theme.meadow))
                } else {
                    Text("Keep the Mac plugged in throughout. A full run takes several hours.")
                        .font(TypeScale.caption).foregroundStyle(Theme.muted)
                }
                if run == nil, !model.calibrationBlockers.isEmpty {
                    NoticeBox(lines: model.calibrationBlockers.map { "Calibration can't start. \($0.hasSuffix(".") ? String($0.dropLast()) : $0)." })
                }
            }

            PageSection(title: "While calibrating") {
                VStack(alignment: .leading, spacing: Space.s) {
                    bullet("Heat protection and sailing pause until it finishes.")
                    bullet("The two discharge steps run from the battery while still plugged in.")
                    bullet("A charge step ends only when the battery reports full and stops taking current, not just when it shows 100%.")
                    bullet("The low point is \(model.settings.calibrationLowPercent)%. If the Mac sleeps, discharging pauses and continues on wake.")
                }
            }
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            // Dusk only while calibration can run here: a colour stands for a state Plateau can reach.
            Circle().fill(model.canUse("Calibration") ? Theme.dusk : Theme.slate).frame(width: 5, height: 5).offset(y: -2)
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
private struct BlockerCaption: View {
    let text: String
    var body: some View {
        Text(text).font(TypeScale.footnote).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
            .accessibilityHidden(true)   // the button carries it as its value
    }
}
