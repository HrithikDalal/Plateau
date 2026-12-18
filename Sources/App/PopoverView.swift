import SwiftUI

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let text = model.menuBarStyle.text(for: model.snapshot)
        HStack(spacing: 3) {
            // The simulator's flask always shows, so pretend data is never mistaken for real.
            if model.isPureSimulation || model.menuBarStyle.showsIcon(text: text) {
                Image(systemName: model.isPureSimulation ? "flask" : Theme.symbol(model.displayMode))
            }
            if let text { Text(text).monospacedDigit() }
        }
    }
}

extension AppModel {
    /// The mode to show: Plateau's when enforced, otherwise what the battery is physically doing.
    var displayMode: ControlMode {
        if isEnforced { return requested.mode }
        guard let s = snapshot else { return requested.mode }
        if !effectivelyPluggedIn { return .onBattery }
        if s.amperageMA < -100 { return .discharging }
        return s.isCharging || s.amperageMA > 50 ? .charging : .pausedByUser
    }

    /// Status chip shared by the popover and the dashboard.
    @ViewBuilder var statusChip: some View {
        if isEnforced {
            Chip(text: Theme.title(requested.mode), color: Theme.color(requested.mode), symbol: Theme.symbol(requested.mode))
        } else {
            Chip(text: "Not enforced", color: Theme.slate, symbol: "circle.dashed", dashed: true)
        }
    }

    /// True in the simulator proper (not the renderer's preview of this Mac).
    var isPureSimulation: Bool { simulation && previewProbe == nil }

    /// How much control Plateau has, stated on every screen so simulation is never mistaken for control.
    @ViewBuilder var modeBanner: some View {
        if isPureSimulation {
            ModeBanner(symbol: "flask", title: "Simulation", color: Theme.dusk,
                       message: "Not connected to this Mac's battery. Every reading and action here is pretend.")
        } else if previewProbe != nil {
            ModeBanner(symbol: "flask", title: "Preview of this Mac", color: Theme.dusk,
                       message: "This Mac's real hardware findings with pretend battery readings. Nothing is controlled.")
        } else if !canUse("Charge limit") && !canUse("Discharge / automatic discharge") {
            ModeBanner(symbol: "eye", title: "Monitoring only", color: Theme.slate,
                       message: limitHeldByMacOS
                           ? "macOS's Charge Limit holds \(limitInForce)%. Plateau reads the battery and plans around that limit; discharge is off until checked."
                           : "Plateau reads the battery but can't control charging on this Mac yet. See Hardware & Safety.")
        }
    }

    var reasonLine: String {
        isEnforced ? requested.reason : "\(requested.reason). Plateau can't enforce this here."
    }

    var gaugeColor: Color { isEnforced ? Theme.color(requested.mode) : Theme.slate }
}

struct PopoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            model.modeBanner
            if let s = model.snapshot {
                readout(s)
                NoticeBox(lines: model.notices)
                ForEach(model.popoverLayout.visibleSections, id: \.self) { section in
                    self.section(section, s)
                }
            } else {
                Text("Reading the battery…").font(TypeScale.body).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            }
            footer
        }
        .padding(Space.l)
        .frame(width: 348)
        .tint(Theme.plateau)
        .environment(\.plateauSimulated, model.isPureSimulation)
    }

    @ViewBuilder
    private func section(_ section: PopoverLayout.Section, _ s: BatterySnapshot) -> some View {
        switch section {
        case .limit:
            Surface(padding: Space.m) {
                VStack(alignment: .leading, spacing: Space.m) {
                    limitRow
                    PlateauGauge(percent: s.percent, limit: model.limitInForce,
                                 sailingFloor: model.settings.sailingEnabled && !model.limitHeldByMacOS ? model.settings.sailingFloor : nil,
                                 color: model.gaugeColor, enforced: model.isEnforced, editable: !model.limitHeldByMacOS || model.canSetMacOSLimit) { model.setLimit($0) }
                        .frame(height: 50)
                        .padding(.top, Space.s)
                    Text(model.reasonLine).font(TypeScale.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .actions:
            actions(s)
        case .keepAwake:
            keepAwakeRow
        case .powerFlow:
            Surface(padding: Space.m) {
                PowerFlowView(snapshot: s, adapterEnabled: !model.chargerHeldOff && (model.requested.adapterEnabled || !model.isUsable("Discharge / automatic discharge")), chargerHeldOff: model.chargerHeldOff, compact: true)
            }
        case .stats:
            stats(s)
        case .history:
            Surface(padding: Space.m) {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("Last 24 hours").font(TypeScale.heading)
                    LevelChart(samples: model.history.window(86_400, endingAt: Date()), limit: model.limitInForce)
                        .frame(height: 80)
                }
            }
        }
    }

    private func readout(_ s: BatterySnapshot) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(s.percent)%").font(TypeScale.readout)
                Text(s.physicalDescription(chargerHeldOff: model.chargerHeldOff, compact: true)).font(TypeScale.caption).foregroundStyle(.secondary)
                if let t = s.timeDescription {
                    Text(t).font(TypeScale.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            model.statusChip
                .padding(.top, Space.s)
        }
    }

    private var keepAwakeRow: some View {
        HStack(spacing: Space.s) {
            Image(systemName: model.sleepControl.isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
                .foregroundStyle(model.sleepControl.isOn ? Theme.ink(Theme.plateau) : .secondary)
            Text("Keep awake").font(TypeScale.heading)
            Spacer()
            KeepAwakeMenu()
        }
    }

    private var limitRow: some View {
        HStack {
            Text("Charge limit").font(TypeScale.heading)
            Spacer()
            if model.canSetMacOSLimit {
                Text("\(model.limitInForce)%").font(TypeScale.smallValue)
                Stepper("", value: Binding(get: { model.limitInForce }, set: { model.setLimit($0) }), in: 80...100, step: 5)
                    .labelsHidden()
                    .help("macOS's own Charge Limit, set through Plateau's helper (80% to 100%)")
            } else if model.limitHeldByMacOS {
                Text("\(model.limitInForce)% · set by macOS").font(TypeScale.smallValue)
                Button("Change") { model.openBatterySettings() }.plateauButton(.secondary, tint: Theme.plateau)
                    .help("Opens System Settings → Battery, where macOS's Charge Limit is set (80% to 100%)")
            } else {
                Text("\(model.settings.chargeLimit)%").font(TypeScale.smallValue)
                Stepper("", value: Binding(get: { model.settings.chargeLimit }, set: { model.setLimit($0) }),
                        in: ChargeSettings.limitRange, step: 5)
                    .labelsHidden()
            }
        }
    }

    private func actions(_ s: BatterySnapshot) -> some View {
        let c = model.controller
        let dischargeReason: String? =
            !model.canUse("Discharge / automatic discharge") ? "Off until the charger control has been checked on this Mac"
            : !model.effectivelyPluggedIn ? "Plug in the charger to run from the battery while plugged in"
            : s.percent <= model.limitInForce ? "Already at or below the \(model.limitInForce)% limit" : nil
        let topUpReason: String? =
            !model.canUse("Top Up") ? "Plateau has no verified way to pause charging here, so there's nothing to lift"
            : !model.effectivelyPluggedIn ? "Plug in the charger first" : nil
        let calibrateReason = model.calibrationBlocker
        return HStack(spacing: Space.s) {
            if c.manualDischargeTarget != nil {
                ActionTile(title: "Stop discharge", symbol: "stop.circle", tint: Theme.ochre) { model.stopDischarge() }
            } else if !model.settings.automaticDischarge {
                ActionTile(title: "Discharge", symbol: "arrow.down.right.circle", tint: Theme.ochre,
                           disabled: dischargeReason != nil, disabledReason: dischargeReason) {
                    model.startDischarge(to: model.limitInForce)
                }
            }
            ActionTile(title: c.topUpActive ? "End Top Up" : "Top Up", symbol: "arrow.up.to.line", tint: Theme.meadow,
                       disabled: !c.topUpActive && topUpReason != nil, disabledReason: topUpReason) {
                model.toggleTopUp()
            }
            if c.calibration != nil {
                ActionTile(title: "Stop calibration", symbol: "xmark.circle", tint: Theme.dusk) { model.stopCalibration() }
            } else {
                ActionTile(title: "Calibrate", symbol: "dial.medium", tint: Theme.dusk,
                           disabled: calibrateReason != nil, disabledReason: calibrateReason) {
                    model.startCalibration()
                }
            }
        }
    }

    private func stats(_ s: BatterySnapshot) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: Space.m, verticalSpacing: Space.m) {
            GridRow {
                StatValue(title: "Health", value: s.healthPercent.map { String(format: "%.0f%%", $0) } ?? "–",
                          detail: s.hardwarePercent.map { String(format: "Gauge reads %.1f%%", $0) }, symbol: "heart")
                StatValue(title: "Cycles", value: s.cycleCount.map(String.init) ?? "–", symbol: "arrow.triangle.2.circlepath")
            }
            GridRow {
                StatValue(title: "Temperature", value: s.temperatureC.map { String(format: "%.1f °C", $0) } ?? "–", symbol: "thermometer.medium")
                StatValue(title: "Battery power", value: formatWatts(s.batteryPowerW),
                          detail: "\(s.amperageMA) mA at \(String(format: "%.2f V", Double(s.voltageMV) / 1000))", symbol: "bolt.horizontal")
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Open dashboard") {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            }
            .plateauButton(.quiet)
            Spacer()
            Text(model.simulation ? "Synthetic data" : model.helper.label)
                .font(TypeScale.footnote).foregroundStyle(.secondary)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .plateauButton(.quiet)
        }
    }
}
