import SwiftUI
import Charts

// MARK: - Schedule

struct SchedulePage: View {
    @Environment(AppModel.self) private var model
    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _actionKind = State<Int>(initialValue: 0)
    private var actionKind: Int { get { _actionKind.wrappedValue } nonmutating set { _actionKind.wrappedValue = newValue } }
    private let _value = State<Int>(initialValue: 80)
    private var value: Int { get { _value.wrappedValue } nonmutating set { _value.wrappedValue = newValue } }
    private let _start = State<Date>(initialValue: Calendar.current.date(bySettingHour: 1, minute: 0, second: 0, of: Date().addingTimeInterval(86_400)) ?? Date())
    private var start: Date { get { _start.wrappedValue } nonmutating set { _start.wrappedValue = newValue } }
    private let _ruleKind: State<Int>
    /// `initialRule` lets the snapshot renderer show the chosen-days form; the app always starts on "Every day".
    init(initialRule: Int = 1) { _ruleKind = State<Int>(initialValue: initialRule) }
    private var ruleKind: Int { get { _ruleKind.wrappedValue } nonmutating set { _ruleKind.wrappedValue = newValue } }
    private let _weekdays = State<Set<Int>>(initialValue: [2, 4, 6])
    private var weekdays: Set<Int> { get { _weekdays.wrappedValue } nonmutating set { _weekdays.wrappedValue = newValue } }

    // The same words as `ScheduleAction.title`, without the value.
    private let actionNames = ["Set charge limit", "Calibrate", "Top up to 100%", "Set limit to the current charge", "Discharge to", "Turn on Low Power Mode", "Turn off Low Power Mode"]
    private let _recentlyDeleted = State<ScheduledTask?>(initialValue: nil)
    /// The last task deleted, offered back with Undo until another is deleted or the page closes.
    private var recentlyDeleted: ScheduledTask? { get { _recentlyDeleted.wrappedValue } nonmutating set { _recentlyDeleted.wrappedValue = newValue } }
    private let ruleNames = ["Once", "Every day", "Weekdays", "Chosen days", "Every 2 weeks", "Every month", "Every year"]

    private func formLabel(_ text: String) -> some View {
        Text(text).font(TypeScale.body).foregroundStyle(Theme.muted).gridColumnAlignment(.leading)
    }

    private var builtAction: ScheduleAction {
        switch actionKind {
        case 0: return .setChargeLimit(value)
        case 1: return .startCalibration
        case 2: return .topUp
        case 3: return .pauseCharging
        case 4: return .dischargeTo(value)
        case 5: return .lowPowerMode(true)
        default: return .lowPowerMode(false)
        }
    }

    private var builtRule: RepeatRule {
        switch ruleKind {
        case 0: return .once
        case 1: return .daily
        case 2: return .weekdays
        case 3: return .weekly(weekdays)
        case 4: return .everyTwoWeeks
        case 5: return .monthly
        default: return .yearly
        }
    }

    var body: some View {
        @Bindable var model = model
        let scheduler = Scheduler()
        let now = Date()
        let upcoming = model.tasks
            .compactMap { t in t.enabled ? scheduler.nextOccurrence(of: t, after: now).map { (t, $0) } : nil }
            .sorted { $0.1 < $1.1 }
        let ordered = model.tasks.sorted { a, b in
            let na = a.enabled ? scheduler.nextOccurrence(of: a, after: now) : nil
            let nb = b.enabled ? scheduler.nextOccurrence(of: b, after: now) : nil
            switch (na, nb) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            default: return false
            }
        }
        VStack(alignment: .leading, spacing: Space.xl) {
            if model.isPureSimulation {
                NoticeBox(lines: ["Your schedule runs on the real battery only, so it waits while the simulator is on. A task that comes due meanwhile is handled as if the Mac had been asleep."])
            }
            PageSection(title: "Up next") {
                if let first = upcoming.first {
                    let (task, date) = first
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(task.action.title).font(TypeScale.value)
                        Text("\(formatDateTime(date)), \(date.formatted(.relative(presentation: .named)))")
                            .font(TypeScale.body).foregroundStyle(Theme.muted)
                        if upcoming.count > 1 {
                            Text("After that, \(upcoming[1].0.action.title.lowercasedFirst), \(formatDateTime(upcoming[1].1))")
                                .font(TypeScale.caption).foregroundStyle(Theme.muted)
                        }
                    }
                } else {
                    Text("Nothing scheduled. Add a task below.").font(TypeScale.body).foregroundStyle(Theme.muted)
                }
            }

            PageSection(title: "New task") {
                VStack(alignment: .leading, spacing: Space.m) {
                    Grid(alignment: .leading, horizontalSpacing: Space.l, verticalSpacing: Space.m) {
                        GridRow {
                            formLabel("Action")
                            HStack(spacing: Space.m) {
                                Picker("Action", selection: _actionKind.projectedValue) { ForEach(actionNames.indices, id: \.self) { Text(actionNames[$0]).tag($0) } }
                                    .labelsHidden().fixedSize()
                                if actionKind == 0 || actionKind == 4 {
                                    Text("\(value)%").font(TypeScale.smallValue)
                                    // A limit task offers only what this Mac's limit takes (80–100% where macOS sets it).
                                    Stepper(actionKind == 4 ? "Discharge target" : "Charge limit", value: _value.projectedValue,
                                            in: actionKind == 4 ? ChargeController.minimumDischargeTarget...100 : model.limitInputRange, step: 5).labelsHidden()
                                }
                            }
                        }
                        GridRow {
                            formLabel("Starts")
                            DatePicker("Starts", selection: _start.projectedValue).labelsHidden()
                        }
                        GridRow {
                            formLabel("Repeats")
                            Picker("Repeats", selection: _ruleKind.projectedValue) { ForEach(ruleNames.indices, id: \.self) { Text(ruleNames[$0]).tag($0) } }
                                .labelsHidden().fixedSize()
                        }
                        if ruleKind == 3 {
                            GridRow {
                                formLabel("On")
                                HStack(spacing: Space.xs) {
                                    ForEach(1...7, id: \.self) { d in
                                        let on = weekdays.contains(d)
                                        Button(Calendar.current.shortWeekdaySymbols[d - 1]) {
                                            if on { weekdays.remove(d) } else { weekdays.insert(d) }
                                        }
                                        .plateauButton(on ? .primary : .quiet)
                                        .accessibilityAddTraits(on ? .isSelected : [])
                                    }
                                }
                            }
                        }
                    }
                    if let hint = model.scheduleHint(for: builtAction) {
                        NoticeBox(lines: [hint])
                    }
                    if actionKind == 1 {
                        Text("Only schedule calibration if the percentage drifts, for example sudden jumps or shutting down early. Each run adds a full charge cycle of wear, so a regular schedule isn't needed on a healthy battery.")
                            .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Add task") { model.addTask(ScheduledTask(action: builtAction, start: start, rule: builtRule)) }
                        .plateauButton(.primary)
                }
            }

            PageSection(title: "Tasks", accessory: {
                Toggle("Run missed tasks on wake", isOn: $model.catchUpMissed).toggleStyle(.switch).controlSize(.small).font(TypeScale.caption)
            }) {
                if model.tasks.isEmpty {
                    Text("No tasks yet. Add one above.").font(TypeScale.body).foregroundStyle(Theme.muted)
                }
                ForEach(ordered) { t in
                    HStack(spacing: Space.m) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.action.title).font(TypeScale.heading)
                                .foregroundStyle(t.enabled ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Theme.muted))
                            Text(t.enabled ? "\(t.rule.title), next \(scheduler.nextOccurrence(of: t, after: Date()).map(formatDateTime) ?? "never")"
                                           : "\(t.rule.title), switched off")
                                .font(TypeScale.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Toggle(t.action.title, isOn: Binding(get: { t.enabled }, set: { model.setTask(t.id, enabled: $0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        Button {
                            recentlyDeleted = t
                            model.deleteTask(t.id)
                        } label: { Image(systemName: "trash") }
                            .plateauButton(.quiet)
                            .help("Delete task")
                            .accessibilityLabel("Delete \(t.action.title)")
                    }
                    .padding(.vertical, Space.xs)
                    Hairline()
                }
                if let gone = recentlyDeleted {
                    HStack(spacing: Space.s) {
                        Text("Deleted \(gone.action.title).").font(TypeScale.caption).foregroundStyle(Theme.muted)
                        Button("Undo") {
                            model.addTask(gone)
                            recentlyDeleted = nil
                        }
                        .plateauButton(.secondary)
                        .keyboardShortcut("z", modifiers: .command)
                    }
                }
                Text("Tasks run while Plateau is open and the Mac is awake, up to one update late. A task noticed more than 10 minutes late is skipped unless missed tasks run on wake.")
                    .font(TypeScale.footnote).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }

            PageSection(title: "Task history") {
                if model.taskLog.isEmpty { Text("Nothing has run yet.").font(TypeScale.body).foregroundStyle(Theme.muted) }
                ForEach(model.taskLog.prefix(30)) { e in
                    HStack {
                        Text(formatDateTime(e.ranAt)).font(TypeScale.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                            .frame(width: 160, alignment: .leading)
                        Text(e.action.title).font(TypeScale.body)
                        Spacer()
                        if e.outcome == "Done" {
                            Chip(text: "Done", color: Theme.meadow)
                        } else {
                            Chip(text: e.outcome, color: Theme.slate, dashed: true)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - History

struct HistoryPage: View {
    @Environment(AppModel.self) private var model
    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _range = State<Double>(initialValue: 86_400.0)
    private var range: Double { get { _range.wrappedValue } nonmutating set { _range.wrappedValue = newValue } }

    var body: some View {
        let samples = model.history.window(range, endingAt: Date())
        VStack(alignment: .leading, spacing: Space.xl) {
            Segmented(options: [("Hour", 3_600.0), ("Day", 86_400.0), ("Week", 604_800.0)], selection: _range.projectedValue,
                      label: "Time range")

            chart("Charge") { LevelChart(samples: samples, limit: model.limitInForce, enforced: model.isEnforced, span: span) }
            chart("Battery temperature", note: heatNote, empty: samples.filter { $0.temperatureC != nil }.count < 2) {
                Chart {
                    ForEach(samples.filter { $0.temperatureC != nil }) { s in
                        LineMark(x: .value("Time", s.timestamp), y: .value("°C", s.temperatureC ?? 0))
                            .foregroundStyle(ChartStyle.neutral).lineStyle(ChartStyle.line)
                    }
                    // Ember means heat, so it marks only the heat threshold, and only where heat protection runs.
                    if heatRuns {
                        RuleMark(y: .value("Threshold", model.settings.maxTemperatureC))
                            .foregroundStyle(Theme.ember.opacity(0.8))
                            .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text(String(format: "Heat threshold %.0f °C", model.settings.maxTemperatureC))
                                    .font(TypeScale.footnote).foregroundStyle(Theme.ink(Theme.ember))
                            }
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0) °C") } } }
                .accessibilityLabel("Battery temperature chart")
                .accessibilityValue(Spoken.chart("Battery temperature", span: span, values: samples.compactMap(\.temperatureC).map { ($0 * 10).rounded() / 10 }, unit: "degrees Celsius")
                                    + (heatRuns ? String(format: " Heat threshold %.0f degrees.", model.settings.maxTemperatureC) : ""))
            }
            chart("Power", note: "Above zero the battery is charging; below zero it's powering the Mac.", empty: samples.count < 2) {
                Chart {
                    ForEach(samples) { s in
                        // Status colours only where they mean their state: charging (meadow), battery power (ochre).
                        AreaMark(x: .value("Time", s.timestamp), yStart: .value("W", 0), yEnd: .value("W", max(0, s.batteryPowerW)),
                                 series: .value("Series", "Charging"))
                            .foregroundStyle(by: .value("Series", "Charging"))
                        AreaMark(x: .value("Time", s.timestamp), yStart: .value("W", 0), yEnd: .value("W", min(0, s.batteryPowerW)),
                                 series: .value("Series", "Powering the Mac"))
                            .foregroundStyle(by: .value("Series", "Powering the Mac"))
                        LineMark(x: .value("Time", s.timestamp), y: .value("W", s.batteryPowerW), series: .value("Series", "Battery"))
                            .foregroundStyle(by: .value("Series", "Battery"))
                            .lineStyle(ChartStyle.line)
                        if let sys = s.systemPowerW {
                            LineMark(x: .value("Time", s.timestamp), y: .value("W", sys), series: .value("Series", "Mac"))
                                .foregroundStyle(by: .value("Series", "Mac"))
                                // Solid: dashed means "not enforced" everywhere else in Plateau.
                                .lineStyle(StrokeStyle(lineWidth: 1.2, lineCap: .round))
                        }
                    }
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.primary.opacity(0.25))
                }
                .chartForegroundStyleScale(["Battery": ChartStyle.neutral, "Mac": Theme.slate,
                                            "Charging": Theme.meadow.opacity(0.45), "Powering the Mac": Theme.ochre.opacity(0.45)])
                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0) W") } } }
                .accessibilityLabel("Battery power chart")
                .accessibilityValue(Spoken.chart("Battery power, positive while charging", span: span,
                                                 values: samples.map { ($0.batteryPowerW * 10).rounded() / 10 }, unit: "watts"))
            }
            chart("Maximum capacity", note: "Changes slowly, over weeks. A flat line over a day is normal.",
                  empty: samples.filter { $0.healthPercent != nil }.count < 2) {
                let health = samples.compactMap(\.healthPercent)
                let lo = ((health.min() ?? 90) - 2).rounded(.down), hi = min(100, ((health.max() ?? 95) + 2).rounded(.up))
                Chart(samples.filter { $0.healthPercent != nil }) { s in
                    LineMark(x: .value("Time", s.timestamp), y: .value("%", s.healthPercent ?? 0))
                        .foregroundStyle(ChartStyle.neutral).lineStyle(ChartStyle.line)
                }
                .chartYScale(domain: lo...hi)
                .accessibilityLabel("Maximum capacity chart")
                .accessibilityValue(Spoken.chart("Maximum capacity", span: span, values: health.map { ($0 * 10).rounded() / 10 }, unit: "percent"))
                .chartYAxis { AxisMarks(values: [lo, (lo + hi) / 2, hi]) { v in AxisGridLine(); AxisValueLabel { Text(String(format: "%.0f%%", v.as(Double.self) ?? 0)) } } }
            }
            Text(model.simulation
                 ? "\(model.history.samples.count) pretend samples, kept in memory only: the simulation saves nothing."
                 : "\(model.history.samples.count) samples stored in ~/Library/Application Support/Plateau.")
                .font(TypeScale.footnote).foregroundStyle(Theme.muted)
        }
    }

    private var span: String { range <= 3_600 ? "last hour" : range <= 86_400 ? "last 24 hours" : "last week" }

    /// Heat protection is switched on and can act here (or in the simulator).
    private var heatRuns: Bool { model.settings.heatProtectionEnabled && model.canUse("Heat protection") }

    private var heatNote: String? {
        heatRuns ? "Above the dashed line, heat protection stops charging." : nil
    }

    private func chart<C: View>(_ title: String, note: String? = nil, empty: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        PageSection(title: title) {
            Surface {
                if empty {
                    Text("Not enough history yet. Plateau records one sample a minute while it runs.")
                        .font(TypeScale.caption).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frame(height: 140)
                } else {
                    content().frame(height: 140)
                }
            }
            if let note { Text(note).font(TypeScale.footnote).foregroundStyle(Theme.muted) }
        }
    }
}

// MARK: - Hardware & Safety

struct HardwarePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.plateauRenderAsNormalMode) private var asNormal

    /// The helper isn't part of this view at all (the simulator, or the renderer's preview).
    private var helperUnused: Bool { model.simulation && !asNormal }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            ForEach(FeatureGrouping.groups(model.features, simulated: model.isPureSimulation, names: Self.displayName)) { group in
                PageSection(title: group.title) {
                    groupHeader(group)
                    ForEach(group.rows) { row in
                        featureRow(row)
                        Hairline()
                    }
                }
            }

            PageSection(title: "Helper and write permissions") {
                Label(helperUnused ? "Not used by the simulator" : model.helper.label, systemImage: "lock.shield").font(TypeScale.body)
                if !helperUnused {
                    Text(model.helper == .notInstalled ? "All hardware writes are off." : model.policyNote)
                        .font(TypeScale.caption).foregroundStyle(Theme.muted)
                }
                Text(model.safetyGuideURL == nil
                     ? "Every hardware change is off by default. Each one is switched on separately, only after it's been checked on this Mac. Checking, removal and undo steps are in docs/SAFETY.md, in the folder Plateau was built from."
                     : "Every hardware change is off by default. Each one is switched on separately, only after it's been checked on this Mac. The safety guide has the checking, removal and undo steps.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                if let guide = model.safetyGuideURL {
                    Button("Open the Safety Guide") { NSWorkspace.shared.open(guide) }
                        .plateauButton(.secondary, tint: Theme.plateau)
                        .help(guide.path)
                }
            }

            PageSection(title: "Builds") {
                VStack(alignment: .leading, spacing: Space.xs) {
                    buildRow("App build", BuildInfo.short)
                    buildRow("Helper code in this app", BuildInfo.helperShort)
                    if !helperUnused, model.helper == .connected {
                        let helperBuild = model.link.helperBuild.map { String($0.prefix(12)) }
                        buildRow("Installed helper", helperBuild ?? "Not reported")
                        // Compared on the helper's own code only: a change to the app's screens isn't a difference.
                        if let helperBuild, helperBuild != BuildInfo.helperShort {
                            Text("The installed helper was built from different helper code than this app's. Reinstall the helper from this build.")
                                .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        } else if helperBuild != nil {
                            Text("The installed helper matches this app's helper code.")
                                .font(TypeScale.caption).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }

            let keys = (model.previewProbe ?? model.probe).keyReport
            if (!model.simulation || asNormal) && !keys.isEmpty {
                PageSection(title: "Battery keys found (read only)") {
                    Text("Technical detail: the System Management Controller keys this Mac reported when Plateau looked, without changing any.")
                        .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    ForEach(keys.keys.sorted(), id: \.self) { k in
                        HStack {
                            Text(k).font(TypeScale.code).frame(width: 60, alignment: .leading)
                            Text(keys[k] ?? "").font(TypeScale.code).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
    }

    /// The state every row in the group shares, its meaning, and a key line they all have, said once.
    private func groupHeader(_ group: FeatureGroup) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                if group.simulated {
                    Chip(text: "Simulated", color: Theme.dusk, symbol: "flask", dashed: true)
                } else {
                    Chip(text: group.badge, color: Theme.color(group.state), symbol: Theme.symbol(group.state), dashed: Theme.isDashed(group.state))
                }
                Text(group.caption).font(TypeScale.caption).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let tech = group.sharedTechnical {
                Text(tech).font(TypeScale.code).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, Space.xs)
        .accessibilityElement(children: .combine)
    }

    /// Name on the left; on the right, a badge only where the row differs from its group, then its own
    /// explanation and key line. Two columns, so the explanation gets the width.
    private func featureRow(_ row: FeatureGroup.Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.l) {
            Text(row.title).font(TypeScale.heading).frame(width: 220, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if let badge = row.badge, let state = row.badgeState {
                    Chip(text: badge, color: Theme.color(state), symbol: Theme.symbol(state), dashed: Theme.isDashed(state))
                        .padding(.bottom, 2)
                }
                if let detail = row.detail {
                    Text(detail).font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                if let tech = row.technical {
                    Text(tech).font(TypeScale.code).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Space.xs)
        .background {
            if DashboardNavigation.shared.highlightedFeature == row.name {
                RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.plateau.opacity(0.12)).padding(.horizontal, -Space.s)
            }
        }
        .accessibilityElement(children: .combine)
        .id(DashboardNavigation.rowID(row.name))
    }

    private func buildRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: Space.m) {
            Text(title).font(TypeScale.body).frame(width: 190, alignment: .leading)
            Text(value).font(TypeScale.code).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    /// The same names the Charge Control page uses, so a feature is called one thing everywhere.
    static let displayName: [String: String] = [
        "Sailing mode": "Sailing",
        "Top Up": "Top up",
        "Discharge / automatic discharge": "Discharge",
        "Keep limit when app is closed": "Keep the limit after quitting",
        "Prevent sleep until limit": "Stay awake until the limit",
        "MagSafe LED": "MagSafe light",
        "Low Power Mode toggle": "Low Power Mode",
        "Per-component power breakdown (SoC/display/USB)": "Power by component",
        "Control while asleep / powered off": "Control while asleep or off",
        "Hardware battery percentage": "Gauge reading",
    ]

}

// MARK: - Settings

struct SettingsPage: View {
    @Environment(AppModel.self) private var model

    private var lowPowerDetail: String {
        if model.simulation { return "Switches the pretend battery's Low Power Mode. Acts only when you plug in, unplug or reach the low level, so a change made by hand stays until then." }
        if !model.policy.lowPowerMode { return "Switching needs the helper with Low Power Mode allowed in its policy, which is off. The rules are kept but do nothing." }
        if model.helper != .connected { return "Switching needs the helper, which isn't running. The rules are kept but do nothing." }
        return "Acts only when you plug in, unplug or reach the low level, so a change made by hand stays until then."
    }

    private var notificationPermissionDetail: String {
        guard model.canPostNotifications else { return "Not in this window: screenshots and tests post nothing." }
        switch model.notificationPermission {
        case nil: return "Not asked yet. macOS asks the first time Plateau has something to tell you, or when you send a test."
        case true?: return "Allowed. Change how they look in System Settings → Notifications → Plateau."
        case false?: return "Turned off in System Settings → Notifications → Plateau, so nothing is shown. Allow them there to use the switches below."
        }
    }

    private var loginDetail: String {
        switch model.loginItemState {
        case .needsApproval:
            return "macOS is waiting for you to allow it in System Settings → General → Login Items."
        case .unavailable(let why):
            return why
        case .on, .off:
            let base = "Opens Plateau in the menu bar when you log in. It's listed in System Settings → General → Login Items."
            return model.runsFromBuildFolder
                ? base + " Plateau is running from its build folder: move it to Applications first, or the login item stops working when the build moves."
                : base
        }
    }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Simulator") {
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

            PageSection(title: "Reading the battery") {
                SettingRow(title: "Update interval", detail: "How often Plateau reads the battery. Every 5 to 10 seconds is plenty.") {
                    HStack(spacing: Space.s) {
                        Slider(value: Binding(get: { model.updateInterval }, set: { model.updateInterval = $0.rounded() }), in: 2...20) { Text("Update interval") }
                            .labelsHidden().frame(width: 150)
                        Text("\(Int(model.updateInterval)) s").font(TypeScale.smallValue).frame(width: 36, alignment: .trailing)
                    }
                }
                Hairline()
                SettingRow(title: "Menu bar shows", detail: "Time left and battery power fall back to the charge when the battery doesn't report them. In the simulator the flask always shows.") {
                    Picker("Menu bar shows", selection: $model.menuBarStyle) {
                        ForEach(MenuBarStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 190)
                }
            }

            PageSection(title: "Menu bar popover") {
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

            PageSection(title: "Notifications") {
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

            PageSection(title: "Keep awake") {
                SettingRow(title: "Keep the Mac awake",
                           detail: model.sleepControlIsReal
                           ? "Stops the Mac sleeping when idle, with a standard macOS power assertion (like caffeinate). Closing the lid or choosing Sleep still sleeps it. Ends when the time is up or Plateau quits."
                           : "In the simulation nothing is held. This only shows how it works.") {
                    KeepAwakeMenu()
                }
                Hairline()
                SettingRow(title: "Keep the display on too", detail: "Otherwise the display may still turn off while the Mac stays awake.") {
                    Toggle("Keep the display on too", isOn: Binding(get: { model.sleepControl.keepDisplayOn },
                                             set: { model.sleepControl.keepDisplayOn = $0 }))
                        .labelsHidden().toggleStyle(.switch)
                }
                Hairline()
                // Lives here with Keep awake: the same kind of power assertion, held only while charging.
                SettingRow(title: "Stay awake until the limit", detail: "Keep the Mac from idling to sleep while it charges toward the limit. Closing the lid still sleeps.",
                           feature: model.feature("Prevent sleep until limit")) {
                    Toggle("Stay awake until the limit", isOn: Binding(get: { model.shownOn(model.settings.preventSleepUntilLimit, feature: "Prevent sleep until limit") },
                                                                       set: { model.settings.preventSleepUntilLimit = $0 }))
                        .labelsHidden().toggleStyle(.switch)
                }
            }

            PageSection(title: "Low Power Mode") {
                SettingRow(title: "Low Power Mode now", detail: "For the power source in use. Shows the current state; changing it from Plateau has to be allowed first.",
                           feature: model.feature("Low Power Mode toggle")) {
                    Toggle("Low Power Mode", isOn: Binding(get: { model.snapshot?.lowPowerMode ?? false }, set: { model.setLowPowerMode($0) }))
                        .labelsHidden().toggleStyle(.switch)
                }
                Hairline()
                SettingRow(title: "Switch it automatically", detail: lowPowerDetail) {
                    Toggle("Switch Low Power Mode automatically", isOn: $model.lowPowerRules.enabled).labelsHidden().toggleStyle(.switch)
                }
                if model.lowPowerRules.enabled {
                    Hairline()
                    SettingRow(title: "On the charger", detail: "When you plug in.") {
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

            PageSection(title: "Shortcuts") {
                Text("In the Shortcuts app, use the Open URL action with one of these links.")
                    .font(TypeScale.body).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(["plateau://limit/80", "plateau://discharge/50", "plateau://topup", "plateau://calibrate",
                             "plateau://pause", "plateau://stop", "plateau://lowpower/1", "plateau://awake/60",
                             "plateau://awake/off"], id: \.self) { link in
                        Text(link).font(TypeScale.code).textSelection(.enabled)
                    }
                }
            }
        }
    }
}

/// One popover section in Settings: shown or hidden, and moved up or down.
private struct PopoverSectionRow: View {
    @Environment(AppModel.self) private var model
    let entry: PopoverLayout.Entry

    var body: some View {
        HStack(spacing: Space.m) {
            Text(entry.section.title).font(TypeScale.body)
                .foregroundStyle(entry.visible ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Theme.muted))
            Spacer()
            Toggle("Show \(entry.section.title)", isOn: Binding(get: { entry.visible },
                                                               set: { model.popoverLayout.setVisible(entry.section, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
            Button { model.popoverLayout.move(entry.section, by: -1) } label: { Image(systemName: "chevron.up") }
                .plateauButton(.quiet)
                // At the end of the list there's nowhere to move: hidden (its space kept), not drawn as
                // "switched off", which is what a dashed outline means in Plateau.
                .disabled(!model.popoverLayout.canMove(entry.section, by: -1))
                .opacity(model.popoverLayout.canMove(entry.section, by: -1) ? 1 : 0)
                .accessibilityHidden(!model.popoverLayout.canMove(entry.section, by: -1))
                .accessibilityLabel("Move \(entry.section.title) up")
            Button { model.popoverLayout.move(entry.section, by: 1) } label: { Image(systemName: "chevron.down") }
                .plateauButton(.quiet)
                // At the end of the list there's nowhere to move: hidden (its space kept), not drawn as
                // "switched off", which is what a dashed outline means in Plateau.
                .disabled(!model.popoverLayout.canMove(entry.section, by: 1))
                .opacity(model.popoverLayout.canMove(entry.section, by: 1) ? 1 : 0)
                .accessibilityHidden(!model.popoverLayout.canMove(entry.section, by: 1))
                .accessibilityLabel("Move \(entry.section.title) down")
        }
        .padding(.vertical, Space.xs)
    }
}
