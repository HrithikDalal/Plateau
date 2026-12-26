import SwiftUI
import Charts

// MARK: - Schedule

struct SchedulePage: View {
    @Environment(AppModel.self) private var model
    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _actionKind = State<ScheduleActionKind>(initialValue: .setLimit)
    private var actionKind: ScheduleActionKind { get { _actionKind.wrappedValue } nonmutating set { _actionKind.wrappedValue = newValue } }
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

    private let _recentlyDeleted = State<ScheduledTask?>(initialValue: nil)
    /// The last task deleted, offered back with Undo until another is deleted or the page closes.
    private var recentlyDeleted: ScheduledTask? { get { _recentlyDeleted.wrappedValue } nonmutating set { _recentlyDeleted.wrappedValue = newValue } }
    private let ruleNames = ["Once", "Every day", "Weekdays", "Chosen days", "Every 2 weeks", "Every month", "Every year"]

    private func formLabel(_ text: String) -> some View {
        Text(text).font(TypeScale.body).foregroundStyle(Theme.muted).gridColumnAlignment(.leading)
    }

    private var builtAction: ScheduleAction { actionKind.action(percent: value) }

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

    /// Why the chosen time can't be added: it would never come, or no day is chosen.
    private var timeProblem: String? {
        if ruleKind == 3 && weekdays.isEmpty { return "Choose at least one day." }
        if ruleKind == 0 && start < Date().addingTimeInterval(-60) { return "That time has passed. Choose a later one." }
        return nil
    }

    var body: some View {
        @Bindable var model = model
        let scheduler = model.scheduler
        let now = Date()
        let upcoming = model.tasks
            .compactMap { t in scheduler.next(t, now: now).map { (t, $0) } }
            .sorted { $0.1 < $1.1 }
        let ordered = model.tasks.sorted { a, b in
            let na = scheduler.next(a, now: now)
            let nb = scheduler.next(b, now: now)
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
                                Picker("Action", selection: _actionKind.projectedValue) {
                                    ForEach(model.scheduleChoices, id: \.kind) { Text($0.label).tag($0.kind) }
                                }
                                    .labelsHidden().fixedSize()
                                if actionKind.takesPercent {
                                    // Never cut to "…" by a long action name beside it.
                                    Text("\(value)%").font(TypeScale.smallValue).fixedSize()
                                    // A limit task offers only what this Mac's limit takes (50–100% where macOS sets it).
                                    Stepper(actionKind == .discharge ? "Discharge target" : "Charge limit", value: _value.projectedValue,
                                            in: actionKind == .discharge ? ChargeController.minimumDischargeTarget...100 : model.limitInputRange, step: 5).labelsHidden()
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
                                        .accessibilityLabel(Calendar.current.weekdaySymbols[d - 1])
                                        .accessibilityAddTraits(on ? .isSelected : [])
                                    }
                                }
                            }
                        }
                    }
                    if let hint = model.scheduleHint(for: builtAction) {
                        NoticeBox(lines: [hint])
                    }
                    if actionKind == .calibrate {
                        Text("Only schedule calibration if the percentage drifts, for example sudden jumps or shutting down early. Each run adds a full charge cycle of wear, so a regular schedule isn't needed on a healthy battery.")
                            .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    if let problem = timeProblem {
                        NoticeBox(lines: [problem])
                    }
                    Button("Add task") {
                        model.addTask(ScheduledTask(action: builtAction, start: start, rule: builtRule))
                        // The new row appears further down the page: VoiceOver hears that it's there.
                        model.announce("Added \(builtAction.title).")
                    }
                        .plateauButton(.primary)
                        .disabled(timeProblem != nil)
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
                            // The same few words as the form's menu when this Mac can't carry it out now.
                            let note = model.scheduleNote(for: t.action).map { ". " + $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
                            Text((t.enabled ? "\(t.rule.title), next \(scheduler.next(t, now: now).map(formatDateTime) ?? "never")"
                                            : "\(t.rule.title), switched off") + note)
                                .font(TypeScale.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Toggle(t.action.title, isOn: Binding(get: { t.enabled }, set: { model.setTask(t.id, enabled: $0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        Button {
                            recentlyDeleted = t
                            model.deleteTask(t.id)
                            model.announce("Deleted \(t.action.title). Undo is under the tasks.")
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
                            model.announce("Added \(gone.action.title) again.")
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
                    HStack(alignment: .firstTextBaseline) {
                        Text(formatDateTime(e.ranAt)).font(TypeScale.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                            .frame(width: 160, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.action.title).font(TypeScale.body)
                            // Any other outcome is a sentence, too long for a chip: it wraps under the action.
                            if e.outcome != "Done" {
                                Text(e.outcome).font(TypeScale.caption).foregroundStyle(Theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        if e.outcome == "Done" { Chip(text: "Done", color: Theme.meadow) }
                    }
                }
            }
        }
    }
}

// MARK: - History

struct HistoryPage: View {
    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _range = State<Double>(initialValue: 86_400.0)

    // The chosen range stays here, so it outlives a closed window.
    var body: some View { WhileOpen { HistoryCharts(range: _range.projectedValue) } }
}

private struct HistoryCharts: View {
    @Environment(AppModel.self) private var model
    @Binding var range: Double

    var body: some View {
        let now = Date()
        let samples = model.history.window(range, endingAt: now)
        let dates = now.addingTimeInterval(-range)...now
        VStack(alignment: .leading, spacing: Space.xl) {
            Segmented(options: [("Hour", 3_600.0), ("Day", 86_400.0), ("Week", 604_800.0)], selection: _range.projectedValue,
                      label: "Time range")

            chart("Charge") { LevelChart(samples: samples, dates: dates, limit: model.chartLimit, enforced: model.isEnforced, span: span) }
            chart("Battery temperature", note: heatNote, empty: samples.filter { $0.temperatureC != nil }.count < 2) {
                Chart {
                    ForEach(samples.filter { $0.temperatureC != nil }.lines(over: range, of: { $0.temperatureC ?? 0 })) { run in
                        ForEach(run.samples) { s in
                            LineMark(x: .value("Time", s.timestamp), y: .value("°C", s.temperatureC ?? 0), series: .value("Run", run.id))
                                .foregroundStyle(ChartStyle.neutral).lineStyle(ChartStyle.line)
                            if run.isLone {
                                PointMark(x: .value("Time", s.timestamp), y: .value("°C", s.temperatureC ?? 0))
                                    .foregroundStyle(ChartStyle.neutral).symbolSize(ChartStyle.dot)
                            }
                        }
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
                // A battery that kept one temperature still needs a scale to read it by.
                .chartYScale(domain: .automatic(includesZero: false, dataType: Double.self) { d in
                    if let lo = d.min(), let hi = d.max(), lo == hi { d = [lo - 1, hi + 1] }
                })
                .chartXScale(domain: dates)
                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text("\(axisNumber(v)) °C").foregroundStyle(Theme.muted) } } }
                .readableTimeAxis()
                .accessibilityLabel("Battery temperature chart")
                .accessibilityValue(Spoken.chart("Battery temperature", span: span, values: samples.compactMap(\.temperatureC).map { ($0 * 10).rounded() / 10 }, unit: "degrees Celsius")
                                    + (heatRuns ? String(format: " Heat threshold %.0f degrees.", model.settings.maxTemperatureC) : ""))
            }
            chart("Power", note: "Above zero the battery is charging; below zero it's powering the Mac.", empty: samples.count < 2) {
                Chart {
                    ForEach(samples.lines(over: range, of: { $0.batteryPowerW }, { $0.systemPowerW ?? 0 })) { run in ForEach(run.samples) { s in
                        // Status colours only where they mean their state: charging (meadow), battery power (ochre).
                        AreaMark(x: .value("Time", s.timestamp), yStart: .value("W", 0), yEnd: .value("W", max(0, s.batteryPowerW)),
                                 series: .value("Run", "Charging \(run.id)"))
                            .foregroundStyle(by: .value("Series", "Charging"))
                        AreaMark(x: .value("Time", s.timestamp), yStart: .value("W", 0), yEnd: .value("W", min(0, s.batteryPowerW)),
                                 series: .value("Run", "Powering \(run.id)"))
                            .foregroundStyle(by: .value("Series", "Powering the Mac"))
                        LineMark(x: .value("Time", s.timestamp), y: .value("W", s.batteryPowerW), series: .value("Run", "Battery \(run.id)"))
                            .foregroundStyle(by: .value("Series", "Battery"))
                            .lineStyle(ChartStyle.line)
                        if run.isLone {
                            PointMark(x: .value("Time", s.timestamp), y: .value("W", s.batteryPowerW))
                                .foregroundStyle(by: .value("Series", "Battery")).symbolSize(ChartStyle.dot)
                        }
                        if let sys = s.systemPowerW {
                            LineMark(x: .value("Time", s.timestamp), y: .value("W", sys), series: .value("Run", "Mac \(run.id)"))
                                .foregroundStyle(by: .value("Series", "Mac"))
                                // Solid: dashed means "not enforced" everywhere else in Plateau.
                                .lineStyle(StrokeStyle(lineWidth: 1.2, lineCap: .round))
                        }
                    } }
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.primary.opacity(0.25))
                }
                .chartXScale(domain: dates)
                .chartForegroundStyleScale(domain: Self.powerSeries.map(\.name), range: Self.powerSeries.map(\.color))
                .chartLegend(position: .bottom, alignment: .leading) {
                    HStack(spacing: Space.s) {
                        ForEach(Self.powerSeries, id: \.name) { s in
                            HStack(spacing: Space.xs) {
                                Circle().fill(s.color).frame(width: 7, height: 7)
                                Text(s.name).font(TypeScale.footnote).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                    .accessibilityHidden(true)   // the chart's own words say which way is charging
                }
                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text("\(axisNumber(v)) W").foregroundStyle(Theme.muted) } } }
                .readableTimeAxis()
                .accessibilityLabel("Battery power chart")
                .accessibilityValue(Spoken.chart("Battery power, positive while charging", span: span,
                                                 values: samples.map { ($0.batteryPowerW * 10).rounded() / 10 }, unit: "watts"))
            }
            chart("Maximum capacity", note: "Changes slowly, over weeks. A flat line over a day is normal.",
                  empty: samples.filter { $0.healthPercent != nil }.count < 2) {
                let health = samples.compactMap(\.healthPercent)
                let axis = CapacityAxis.range(health), lo = axis.lowerBound, hi = axis.upperBound
                Chart(samples.filter { $0.healthPercent != nil }.lines(over: range, of: { $0.healthPercent ?? 0 })) { run in
                    ForEach(run.samples) { s in
                        LineMark(x: .value("Time", s.timestamp), y: .value("%", s.healthPercent ?? 0), series: .value("Run", run.id))
                            .foregroundStyle(ChartStyle.neutral).lineStyle(ChartStyle.line)
                        if run.isLone {
                            PointMark(x: .value("Time", s.timestamp), y: .value("%", s.healthPercent ?? 0))
                                .foregroundStyle(ChartStyle.neutral).symbolSize(ChartStyle.dot)
                        }
                    }
                }
                .chartYScale(domain: axis)
                .chartXScale(domain: dates)
                .readableTimeAxis()
                .accessibilityLabel("Maximum capacity chart")
                .accessibilityValue(Spoken.chart("Maximum capacity", span: span, values: health.map { ($0 * 10).rounded() / 10 }, unit: "percent"))
                .chartYAxis { AxisMarks(values: [lo, (lo + hi) / 2, hi]) { v in AxisGridLine(); AxisValueLabel { Text(String(format: "%.0f%%", v.as(Double.self) ?? 0)).foregroundStyle(Theme.muted) } } }
            }
            if samples.runs.count > 1 {
                Text("Where a line breaks, nothing was read: the Mac was asleep, or Plateau was closed.")
                    .font(TypeScale.footnote).foregroundStyle(Theme.muted)
            }
            Text(model.simulation
                 ? "\(model.history.samples.count) pretend samples, kept in memory only: the simulation saves nothing."
                 : "\(model.history.samples.count) samples stored in ~/Library/Application Support/Plateau.")
                .font(TypeScale.footnote).foregroundStyle(Theme.muted)
        }
    }

    /// A mark between whole numbers keeps its decimals: as whole numbers a quiet day's read "30, 30, 31, 31".
    private func axisNumber(_ v: AxisValue) -> String {
        signed((v.as(Double.self) ?? 0).formatted(.number.precision(.fractionLength(0...2))))
    }

    private static let powerSeries: [(name: String, color: Color)] = [
        ("Battery", ChartStyle.neutral), ("Mac", Theme.slate),
        ("Charging", Theme.meadow.opacity(0.45)), ("Powering the Mac", Theme.ochre.opacity(0.45)),
    ]

    private var span: String { range <= 3_600 ? "last hour" : range <= 86_400 ? "last 24 hours" : "last week" }

    /// Heat protection is switched on and can act here (or in the simulator).
    private var heatRuns: Bool { model.settings.heatProtectionEnabled && model.canUse(.heatProtection) }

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

    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _technicalOpen: State<Bool>
    private var technicalOpen: Bool { get { _technicalOpen.wrappedValue } nonmutating set { _technicalOpen.wrappedValue = newValue } }
    /// `technicalOpen` lets the snapshot renderer show Technical details open; the app starts it closed.
    init(technicalOpen: Bool = false) { _technicalOpen = State<Bool>(initialValue: technicalOpen) }

    /// The helper isn't part of this view at all (the simulator, or the renderer's preview).
    private var helperUnused: Bool { model.simulation && !asNormal }
    /// What the Helper section shows. The renderer's normal-mode preview has no helper: not installed.
    private var helperSetup: HelperSetupState {
        if helperUnused { return .unused }
        return model.helperSetupShown(asNormal: asNormal)
    }

    /// The helper and its checks first, since they decide everything below; then what works
    /// and what waits, in plain words; key names, commands and builds last, folded away.
    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            PageSection(title: "Helper") {
                HelperSetupControls(state: helperSetup, running: model.helperActionRunning, result: model.helperActionResult,
                                    blocker: model.helperActionBlocker, startBlocker: model.helperActionBlocker(for: .start),
                                    perform: { model.performHelperAction($0) }, voiceOverRow: $voiceOverRow)
                if let guide = model.safetyGuideURL {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text("The Safety Guide says what each check does and how everything is put back.")
                            .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        Button("Open the Safety Guide") { NSWorkspace.shared.open(guide) }
                            .plateauButton(.quiet)
                            .fixedSize()
                            .help(guide.path)
                    }
                } else {
                    Text("docs/SAFETY.md, in the folder Plateau was built from, says what each check does and how everything is put back.")
                        .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .id(DashboardNavigation.helperID)

            if !helperUnused { SetupSection(voiceOverRow: $voiceOverRow) }

            ForEach(groups) { group in
                PageSection(title: group.title) {
                    groupHeader(group)
                    ForEach(group.rows) { row in
                        featureRow(row)
                        Hairline()
                    }
                }
                .id(DashboardNavigation.groupID(group.id))
            }

            DisclosureGroup(isExpanded: Binding(get: { technicalOpen }, set: { technicalOpen = $0 })) {
                technicalDetails.padding(.top, Space.s)
            } label: {
                Text("Technical details").font(TypeScale.heading).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
            }
        }
        .onChange(of: DashboardNavigation.shared.highlightedFeature, initial: true) { _, row in
            if let row { voiceOverRow = row }
        }
    }

    /// Keys, commands, the helper's policy and the builds: for someone checking how Plateau does it.
    @ViewBuilder private var technicalDetails: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            let mechanisms = model.features.filter { !$0.hidden && $0.technical != nil }
            if !model.isPureSimulation, !mechanisms.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("How each feature works").font(TypeScale.body)
                    ForEach(mechanisms) { f in
                        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                            Text(Self.displayName[f.name] ?? f.name).font(TypeScale.caption).frame(width: 190, alignment: .leading)
                            Text(f.technical ?? "").font(TypeScale.code).foregroundStyle(Theme.muted)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !helperUnused, model.helper != .notInstalled {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("The helper's policy").font(TypeScale.body)
                    Text(model.policyNote).font(TypeScale.code).foregroundStyle(Theme.muted)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Builds").font(TypeScale.body)
                Text(AboutPlateau.buildsLine(info: Bundle.main.infoDictionary))
                    .font(TypeScale.caption).foregroundStyle(Theme.muted)
                buildRow("App build", BuildInfo.short)
                buildRow("Helper code in this app", BuildInfo.helperShort)
                if !helperUnused, model.helper == .connected {
                    let helperBuild = model.link.helperBuild.map { String($0.prefix(12)) }
                    buildRow("Installed helper", helperBuild ?? "Not reported")
                    // Compared on the helper's own code only: a change to the app's screens isn't a difference.
                    if let helperBuild, helperBuild != BuildInfo.helperShort {
                        Text("The installed helper was built from different helper code than this app's. Update the helper above.")
                            .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    } else if helperBuild != nil {
                        Text("The installed helper matches this app's helper code.")
                            .font(TypeScale.caption).foregroundStyle(Theme.muted)
                    }
                }
            }
            let keys = (model.previewProbe ?? model.probe).keyReport
            if (!model.simulation || asNormal) && !keys.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("Battery keys found (read only)").font(TypeScale.body)
                    Text("The System Management Controller keys this Mac reported when Plateau looked, without changing any.")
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
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The state every row in the group shares and its meaning, said once.
    private func groupHeader(_ group: FeatureGroup) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            if group.simulated {
                Chip(text: "Simulated", color: Theme.dusk, symbol: "flask", dashed: true)
            } else if let badge = group.badge {
                Chip(text: badge, color: Theme.color(group.state), symbol: Theme.symbol(group.state), dashed: Theme.isDashed(group.state))
            }
            Text(group.caption).font(TypeScale.caption).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, Space.xs)
        .accessibilityElement(children: .combine)
    }

    /// Name on the left; on the right, a badge only where the row differs from its group, then its own
    /// explanation. Two columns, so the explanation gets the width.
    private var groups: [FeatureGroup] {
        FeatureGrouping.groups(model.features, simulated: model.isPureSimulation, names: Self.displayName)
    }

    /// Where a greyed tile's click lands: VoiceOver moves to the row too.
    @AccessibilityFocusState private var voiceOverRow: String?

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
        .accessibilityFocused($voiceOverRow, equals: row.name)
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
        "Top Up": "Top up",
        "Discharge / automatic discharge": "Discharge",
        "Low Power Mode toggle": "Low Power Mode",
        "High Power Mode rules": "High Power Mode",
        "Per-component power breakdown (SoC/display/USB)": "Power by component",
        "Hardware battery percentage": "Gauge reading",
    ]

}
