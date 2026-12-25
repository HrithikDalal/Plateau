import AppKit
import SwiftUI

// Settings, split into pages by what they're for: each sidebar page holds one kind of
// setting, instead of one long scroll mixing preferences, a layout editor, the simulator and links.

/// Plateau's general preferences; ⌘, opens it.
struct SettingsPage: View {
    @Environment(AppModel.self) private var model

    /// The Energy Mode check, by its name on the setup row: Low Power Mode is Energy Mode's Low Power.
    private var energyCheck: String { "the \(SetupRow.title(.powerMode)) check" }

    private var lowPowerNowDetail: String {
        model.canSwitchLowPowerMode
            ? "For the power source in use: the charger or the battery."
            : "Shows the current state for the power source in use. Plateau can change it once \(energyCheck) has passed on this Mac."
    }

    // The helper first: without it no check runs (no "policy" or "supervised check").
    private var lowPowerDetail: String {
        if model.simulation { return "Switches the pretend battery's Low Power Mode. Acts only when you plug in, unplug or reach the low level, so a change made by hand stays until then." }
        if model.helper != .connected { return "Switching needs Plateau's helper, then \(energyCheck) on this Mac. Your rules are kept until then." }
        if !model.policy.powerMode { return "Switching waits for \(energyCheck) on this Mac. Your rules are kept until then." }
        return "Acts only when you plug in, unplug or reach the low level, so a change made by hand stays until then."
    }

    private var highPowerDetail: String {
        if model.simulation { return "The simulator has no Energy Mode of its own, so this stays off here." }
        if model.helper != .connected { return "Switching needs the helper, then \(energyCheck) on this Mac." }
        if !model.policy.powerMode { return "Switching waits for \(energyCheck) on this Mac." }
        let base = "On the charger: High Power while the charger is strong enough and the battery is cooler than the threshold, otherwise Automatic. Acts only when you plug in or the temperature crosses the threshold; on battery nothing changes."
        return model.energyModeLastSwitchText.map { base + " " + $0 } ?? base
    }

    private var chargerAtLeastDetail: String {
        let base = "Weaker chargers keep Automatic, so High Power doesn't drain the battery while plugged in."
        guard let w = model.snapshot?.adapterRatedWatts else { return base }
        return base + " This charger: \(Int(w.rounded())) W."
    }

    /// Both rule sets change the same macOS setting on the charger, so Low Power's choice there waits.
    private var energyRulesActOnCharger: Bool { model.energyModeRules.enabled && model.canSwitchEnergyMode }

    private var loginDetail: String {
        switch model.loginItemState {
        case .needsApproval:
            return "macOS is waiting for you to allow it in System Settings → General → Login Items."
        case .unavailable(let why):
            return why
        case .on, .off:
            let base = "Opens Plateau in the menu bar when you log in. It's listed in System Settings → General → Login Items."
            return model.runsFromBuildFolder
                ? base + " Plateau isn't in your Applications folder. Move it there first, or it stops opening at login when you move or delete this copy."
                : base
        }
    }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Startup") {
                SettingRow(title: "Open at login", detail: loginDetail) {
                    Toggle("Open Plateau at login",
                           isOn: Binding(get: { model.loginItemState == .on || model.loginItemState == .needsApproval },
                                         set: { model.setOpenAtLogin($0) }))
                        .labelsHidden().toggleStyle(.switch)
                        .disabled({ if case .unavailable = model.loginItemState { return true }; return false }())
                }
            }
            .onAppear { model.refreshLoginItem() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.refreshLoginItem()    // back from System Settings, where it's allowed
            }

            PageSection(title: "Reading the battery") {
                SettingRow(title: "Update interval", detail: "How often Plateau reads the battery. Every 5 to 10 seconds is plenty.") {
                    HStack(spacing: Space.s) {
                        Slider(value: Binding(get: { model.updateInterval }, set: { model.updateInterval = $0.rounded() }), in: 2...20) { Text("Update interval") }
                            .labelsHidden().frame(width: 150)
                        Text("\(Int(model.updateInterval)) s").font(TypeScale.smallValue).frame(width: 36, alignment: .trailing)
                    }
                }
            }

            PageSection(title: "Keep awake") {
                SettingRow(title: "Keep the Mac awake",
                           detail: model.sleepControlIsReal
                           ? "Stops the Mac sleeping while it's idle. Closing the lid or choosing Sleep still puts it to sleep. Ends when the time is up or Plateau quits."
                           : "In the simulation nothing is held. This only shows how it works.") {
                    KeepAwakeMenu()
                }
                Hairline()
                SettingRow(title: "Keep the display on too", detail: "Otherwise the display may still turn off while the Mac stays awake.") {
                    Toggle("Keep the display on too", isOn: Binding(get: { model.sleepControl.keepDisplayOn },
                                             set: { model.sleepControl.keepDisplayOn = $0 }))
                        .labelsHidden().toggleStyle(.switch)
                }
            }

            PageSection(title: "Low Power Mode") {
                SettingRow(title: "Low Power Mode now", detail: lowPowerNowDetail,
                           feature: model.feature(.lowPowerMode)) {
                    Toggle("Low Power Mode", isOn: Binding(get: { model.snapshot?.lowPowerMode ?? false }, set: { model.setLowPowerMode($0) }))
                        .labelsHidden().toggleStyle(.switch)
                        .disabled(model.readingLost)   // no reading: neither its state nor the source is known
                }
                Hairline()
                SettingRow(title: "Switch Low Power Mode automatically", detail: lowPowerDetail) {
                    Toggle("Switch Low Power Mode automatically", isOn: $model.lowPowerRules.enabled).labelsHidden().toggleStyle(.switch)
                }
                if model.lowPowerRules.enabled {
                    Hairline()
                    SettingRow(title: "On the charger", detail: energyRulesActOnCharger
                               ? "When you plug in. Skipped while High Power Mode's rules act: both change the same macOS setting."
                               : "When you plug in.") {
                        Segmented(options: LowPowerRules.Action.allCases.map { ($0.title, $0) }, selection: $model.lowPowerRules.onCharger,
                                  label: "Low Power Mode on the charger")
                    }
                    Hairline()
                    SettingRow(title: "On battery", detail: "When you unplug.") {
                        Segmented(options: LowPowerRules.Action.allCases.map { ($0.title, $0) }, selection: $model.lowPowerRules.onBattery,
                                  label: "Low Power Mode on battery")
                    }
                    Hairline()
                    SettingRow(title: "Turn it on at low battery", detail: "On battery, at or below this level.") {
                        Segmented(options: [("Never", nil), ("10%", 10), ("20%", 20), ("30%", 30)] as [(String, Int?)],
                                  selection: $model.lowPowerRules.lowPercent, label: "Low Power Mode at low battery")
                    }
                }
            }

            PageSection(title: "High Power Mode") {
                Text("High Power is one of macOS's Energy Modes, with Automatic and Low Power. macOS keeps one for the charger and one for battery. Only some Macs have High Power: System Settings → Battery lists it under Energy Mode if yours does.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                // Off whenever it can't act, whatever is saved: the saved choice waits for the helper.
                SettingRow(title: "Energy Mode now", detail: model.energyModeNowText.map { "\($0)." } ?? "Not read yet.") {
                    EmptyView()
                }
                Hairline()
                SettingRow(title: "Switch High Power Mode automatically", detail: highPowerDetail,
                           feature: model.simulation ? nil : model.feature(.highPowerRules)) {
                    Toggle("Switch High Power Mode automatically",
                           isOn: Binding(get: { model.energyModeRules.enabled && model.canSwitchEnergyMode },
                                         set: { model.energyModeRules.enabled = $0 }))
                        .labelsHidden().toggleStyle(.switch)
                        .disabled(!model.canSwitchEnergyMode)
                }
                if model.energyModeRules.enabled && model.canSwitchEnergyMode {
                    Hairline()
                    SettingRow(title: "Charger at least", detail: chargerAtLeastDetail) {
                        Segmented(options: EnergyModeRules.wattChoices.map { ("\($0) W", $0) }, selection: $model.energyModeRules.minimumChargerWatts,
                                  label: "Minimum charger for High Power")
                    }
                    Hairline()
                    SettingRow(title: "Battery cooler than", detail: "At this temperature it goes back to Automatic, and returns to High Power 2 °C below it.") {
                        // The standard value-plus-stepper pair.
                        Text("\(model.energyModeRules.maxBatteryTemperatureC) °C").font(TypeScale.smallValue).monospacedDigit()
                        Stepper("Battery temperature threshold", value: $model.energyModeRules.maxBatteryTemperatureC,
                                in: EnergyModeRules.temperatureRange).labelsHidden()
                            .accessibilityValue("\(model.energyModeRules.maxBatteryTemperatureC) degrees")
                    }
                    if model.lowPowerRules.enabled && model.lowPowerRules.onCharger != .leave {
                        Text("While these rules act, Low Power Mode's \"On the charger\" choice is skipped: both change the same macOS setting.")
                            .font(TypeScale.footnote).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }
}

/// What the menu bar shows, and the popover's layout.
struct MenuBarSettingsPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Menu bar") {
                SettingRow(title: "Menu bar shows", detail: "Time left and battery power fall back to the charge when the battery doesn't report them. In the simulator the flask always shows.") {
                    Picker("Menu bar shows", selection: $model.menuBarStyle) {
                        ForEach(MenuBarStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 190)
                }
            }

            PageSection(title: "Popover") {
                SettingRow(title: "Layout", detail: model.popoverLayout.preset == nil
                           ? "Custom. Pick a preset to start again."
                           : "The charge, the status and any warnings always show at the top.") {
                    Segmented(options: PopoverLayout.Preset.allCases.map { ($0.title, Optional($0)) },
                              selection: Binding(get: { model.popoverLayout.preset },
                                                 set: { if let p = $0 { model.popoverLayout.apply(p) } }),
                              label: "Popover layout")
                }
                ForEach(model.popoverLayout.entries, id: \.section) { entry in
                    Hairline()
                    PopoverSectionRow(entry: entry)
                }
            }
        }
    }
}

/// Which events post a notification, and macOS's permission for them.
struct NotificationsPage: View {
    @Environment(AppModel.self) private var model

    private var notificationPermissionDetail: String {
        guard model.canPostNotifications else { return "This preview doesn't post notifications." }
        switch model.notificationPermission {
        case nil: return "Not asked yet. macOS asks the first time Plateau has something to tell you, or when you send a test."
        case true?: return "Allowed. Change how they look in System Settings → Notifications → Plateau."
        case false?: return "Turned off in System Settings → Notifications → Plateau, so nothing is shown. Allow them there to use the switches below."
        }
    }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "What to tell you about") {
                SettingRow(title: "Permission", detail: notificationPermissionDetail) {
                    // Refused in System Settings: the way out is there, not a test that shows nothing.
                    if model.notificationPermission == false {
                        Button("Open Notifications Settings") { model.openNotificationSettings() }
                            .plateauButton()
                    } else {
                        Button("Send a test") { model.sendTestNotification() }
                            .plateauButton()
                            .disabled(!model.canPostNotifications)
                    }
                }
                ForEach(NotificationKind.allCases, id: \.self) { kind in
                    Hairline()
                    let unavailable = model.notificationUnavailable(kind)
                    SettingRow(title: kind.title, detail: unavailable.map { "\(kind.detail) \($0)" } ?? kind.detail) {
                        Toggle(kind.title, isOn: Binding(get: { model.notificationSettings.isOn(kind) && unavailable == nil },
                                                         set: { model.notificationSettings.set(kind, on: $0) }))
                            .labelsHidden().toggleStyle(.switch)
                            .disabled(unavailable != nil || model.notificationPermission == false)
                    }
                }
                Hairline()
                SettingRow(title: "In the simulator too", detail: "Off: the simulator's pretend events only show on screen.") {
                    Toggle("Notify in the simulator", isOn: $model.notificationSettings.notifyInSimulation)
                        .labelsHidden().toggleStyle(.switch)
                }
            }
            .onAppear { model.refreshNotificationPermission() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.refreshNotificationPermission()   // back from System Settings, where they're allowed
            }
        }
    }
}

/// The pretend battery: a mode that changes every screen, so it has a page of its own.
struct SimulatorPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Pretend battery") {
                SettingRow(title: "Use the simulator", detail: model.hardwareAvailable
                           ? "Drive a pretend battery instead of the real one. While it's on, the real battery is left entirely to macOS."
                           : "Plateau was opened for the simulation only, so the real battery is never touched.") {
                    Toggle("Use the simulator", isOn: $model.simulation).labelsHidden().toggleStyle(.switch).disabled(!model.hardwareAvailable)
                }
                if model.simulation {
                    Hairline()
                    SettingRow(title: "Speed", detail: "Simulated seconds per real second.") {
                        Segmented(options: [("1×", 1.0), ("60×", 60.0), ("600×", 600.0)], selection: $model.simSpeed, label: "Simulator speed")
                    }
                    Hairline()
                    SettingRow(title: "Charger connected", detail: "Plug or unplug the pretend charger.") {
                        Toggle("Charger connected", isOn: $model.sim.pluggedIn).labelsHidden().toggleStyle(.switch)
                    }
                    Hairline()
                    SettingRow(title: "Charger rating", detail: "The pretend Mac draws about 9 W. A 5 W phone charger can't keep up: after a minute Plateau warns that it's too weak.") {
                        Segmented(options: [("5 W", 5.0), ("30 W", 30.0), ("67 W", 67.0), ("96 W", 96.0)], selection: $model.sim.adapterW,
                                  label: "Simulated charger rating")
                    }
                    Hairline()
                    SettingRow(title: "Room temperature", detail: "Raise it to watch heat protection step in.") {
                        HStack(spacing: Space.s) {
                            Text(String(format: "%.0f °C", model.sim.ambientC)).font(TypeScale.smallValue)
                            Stepper("Room temperature", value: $model.sim.ambientC, in: 15...40).labelsHidden()
                        }
                    }
                }
            }
        }
    }
}

/// Links the Shortcuts app can open, each with what it does and a Copy button.
struct ShortcutsPage: View {
    @Environment(AppModel.self) private var model
    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _copied = State<String?>(initialValue: nil)
    /// The link last copied, whose button says so.
    private var copied: String? { get { _copied.wrappedValue } nonmutating set { _copied.wrappedValue = newValue } }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Links") {
                Text("In the Shortcuts app, add the Open URL action and paste one of these links into it.")
                    .font(TypeScale.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                let links = model.shortcutLinks
                ForEach(links, id: \.link) { entry in
                    if entry.link != links.first?.link { Hairline() }
                    row(entry)
                }
            }
        }
    }

    private func row(_ entry: ShortcutLink) -> some View {
        HStack(alignment: .center, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.link).font(TypeScale.code).textSelection(.enabled)
                Text(entry.summary).font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Space.m)
            // Only where this Mac can't do it as things stand: the badge says what's missing.
            if let feature = entry.feature, !model.canUse(feature) {
                FeatureBadge(status: model.feature(feature))
            }
            Button(copied == entry.link ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.link, forType: .string)
                copied = entry.link
            }
            .plateauButton(.quiet)
            .fixedSize()
            .help("Copy \(entry.link)")
            .accessibilityLabel("Copy \(entry.link)")
            .accessibilityValue(copied == entry.link ? "Copied" : "")
        }
        .padding(.vertical, Space.xs)
    }
}

/// One popover section in Settings: shown or hidden, and dragged by its handle to a new place, or moved
/// with its up and down buttons (the keyboard's way), its right-click menu, or VoiceOver's actions.
private struct PopoverSectionRow: View {
    @Environment(AppModel.self) private var model
    let entry: PopoverLayout.Entry
    private let _targeted = State<Bool>(initialValue: false)
    private var targeted: Bool { get { _targeted.wrappedValue } nonmutating set { _targeted.wrappedValue = newValue } }

    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "line.3.horizontal").foregroundStyle(Theme.muted)
                .help("Drag to move")
                .accessibilityHidden(true)
            Text(entry.section.title).font(TypeScale.body)
                .foregroundStyle(entry.visible ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Theme.muted))
            Spacer()
            moveButton(up: true).opacity(isFirst ? 0 : 1).disabled(isFirst)
            moveButton(up: false).opacity(isLast ? 0 : 1).disabled(isLast)
            Toggle("Show \(entry.section.title)", isOn: Binding(get: { entry.visible },
                                                               set: { model.popoverLayout.setVisible(entry.section, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(.vertical, Space.xs)
        .contentShape(Rectangle())
        // The row a dragged section would take the place of.
        .background {
            if targeted { RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.plateau.opacity(0.12)).padding(.horizontal, -Space.s) }
        }
        .draggable(entry.section.rawValue)
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let dragged = PopoverLayout.Section(rawValue: raw) else { return false }
            return model.popoverLayout.move(dragged, onto: entry.section)
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button("Move Up") { model.popoverLayout.move(entry.section, by: -1) }.disabled(isFirst)
            Button("Move Down") { model.popoverLayout.move(entry.section, by: 1) }.disabled(isLast)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(entry.section.title)
        .accessibilityAction(named: "Move up") { model.popoverLayout.move(entry.section, by: -1) }
        .accessibilityAction(named: "Move down") { model.popoverLayout.move(entry.section, by: 1) }
    }

    private var index: Int { model.popoverLayout.entries.firstIndex { $0.section == entry.section } ?? 0 }
    private var isFirst: Bool { index == 0 }
    private var isLast: Bool { index == model.popoverLayout.entries.count - 1 }

    private func moveButton(up: Bool) -> some View {
        // Arrows in the one button style, not bare chevrons, which read as disclosure.
        Button { model.popoverLayout.move(entry.section, by: up ? -1 : 1) } label: {
            Image(systemName: up ? "arrow.up" : "arrow.down").font(.system(size: 11, weight: .semibold))
        }
        .plateauButton(.quiet)
        .help(up ? "Move up" : "Move down")
        .accessibilityLabel(up ? "Move \(entry.section.title) up" : "Move \(entry.section.title) down")
    }
}
