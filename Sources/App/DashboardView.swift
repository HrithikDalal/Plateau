import SwiftUI
import Charts

enum DashboardPage: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case history = "History"
    case control = "Charge Control"
    case calibration = "Calibration"
    case schedule = "Schedule"
    case hardware = "Hardware & Safety"
    case settings = "Settings"
    case menuBar = "Menu Bar"
    case notifications = "Notifications"
    case simulator = "Simulator"
    case shortcuts = "Shortcuts"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.50percent"
        case .history: return "chart.xyaxis.line"
        case .control: return "slider.horizontal.3"
        case .calibration: return "dial.medium"
        case .schedule: return "calendar.badge.clock"
        case .hardware: return "checkmark.shield"
        case .settings: return "gearshape"
        case .menuBar: return "menubar.rectangle"
        case .notifications: return "bell.badge"
        case .simulator: return "flask"
        case .shortcuts: return "link"
        }
    }

    /// The page's colour in the sidebar and its header: one per page so the list can be scanned, taken
    /// from the feature it owns where it owns one (calibration dusk, schedule and history the time blues).
    var tint: Color {
        switch self {
        case .overview: return Theme.plateau
        case .history: return Theme.sky
        case .control: return Theme.meadow
        case .calibration: return Theme.dusk
        case .schedule: return Theme.ochre
        case .hardware: return Theme.stone
        case .settings: return Theme.slate
        case .menuBar: return Theme.plateau
        case .notifications: return Theme.ember
        case .simulator: return Theme.dusk
        case .shortcuts: return Theme.sky
        }
    }

    var summary: String {
        switch self {
        case .overview: return "What the battery is doing now and what Plateau wants it to do."
        case .history: return "How charge, temperature and power have moved. One sample a minute, kept for a week."
        case .control: return "Where charging stops, and what happens around heat."
        case .calibration: return "Re-teaches the battery gauge its full range. Worth running when the percentage seems off, not on a fixed habit."
        case .schedule: return "What runs next, and actions at set times while the Mac is awake."
        case .hardware: return "Plateau's helper, the checks it runs on this Mac, and what works here."
        case .settings: return "Opening at login, reading the battery, keeping the Mac awake, and Low Power and High Power Mode."
        case .menuBar: return "What the menu bar shows, and what the popover holds and in which order."
        case .notifications: return "Which events Plateau tells you about."
        case .simulator: return "A pretend battery to try every feature on, without touching the real one."
        case .shortcuts: return "Links the Shortcuts app can open to drive Plateau."
        }
    }

    /// Sidebar groups: the structure tells you what kind of page it is. Hardware & Safety, where the
    /// helper is installed and its checks show, leads Plateau's own pages; the Simulator, a tool, ends
    /// them.
    static let groups: [(String, [DashboardPage])] = [
        ("Battery", [.overview, .history]),
        ("Charging", [.control, .calibration, .schedule]),
        ("Plateau", [.hardware, .settings, .menuBar, .notifications, .shortcuts, .simulator]),
    ]
}

/// The page frame used by both the window and the snapshot renderer.
struct PageShell: View {
    @Environment(AppModel.self) private var model
    let page: DashboardPage
    /// The window pins the banner, the unreadable warning and the answer to a button press above the
    /// scrolling page: scrolled out of view, pretend readings looked real, and an answer went unseen.
    var pinsMessages = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            PageHeader(title: page.rawValue, summary: page.summary, symbol: page.symbol, tint: page.tint)
            if !pinsMessages { ModeBannerView(linksToHardware: page != .hardware) }
            WarningBox(lines: pinsMessages ? model.warnings.filter { $0 != AppModel.batteryUnreadableNotice } : model.warnings)
            NoticeBox(lines: model.notices)
            if !pinsMessages { ActionMessageBar() }
            switch page {
            case .overview: WhileOpen { OverviewPage() }
            case .history: HistoryPage()
            case .control: ChargeControlPage()
            case .calibration: CalibrationPage()
            case .schedule: SchedulePage()
            case .hardware: HardwarePage()
            case .settings: SettingsPage()
            case .menuBar: MenuBarSettingsPage()
            case .notifications: NotificationsPage()
            case .simulator: SimulatorPage()
            case .shortcuts: ShortcutsPage()
            }
        }
        .padding(Space.xxl)
        .frame(maxWidth: 780, alignment: .leading)
        .tint(Theme.plateau)
        .environment(\.plateauSimulated, model.isPureSimulation)
    }
}

/// Which dashboard page shows. Shared so the popover and ⌘, can open the window on a given page.
@Observable
@MainActor
final class DashboardNavigation {
    static let shared = DashboardNavigation()
    var page: DashboardPage = .overview
    /// A Hardware & Safety row to scroll to once the page shows; cleared after use.
    var focusFeature: String?
    /// The row just scrolled to, tinted so the eye finds it (the Helper section isn't), until another row is asked for or the page
    /// is left (two seconds was easy to miss).
    var highlightedFeature: String?
    /// Scroll Hardware & Safety to its Helper section once the page shows; cleared after use.
    var focusHelper = false

    /// The scroll id of Hardware & Safety's Helper section.
    static let helperID = "section:helper"
    /// The scroll id of a feature's row on Hardware & Safety.
    static func rowID(_ feature: String) -> String { "feature:" + feature }
    /// The scroll id of a check's row under "Setting up on this Mac", and its highlight.
    static func setupID(_ check: SetupFeature) -> String { "setup:" + check.rawValue }
    /// The scroll id of a group on Hardware & Safety: its heading, where the reason its rows share is.
    static func groupID(_ group: String) -> String { "group:" + group }
}

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var nav: DashboardNavigation { DashboardNavigation.shared }
    private var page: DashboardPage { get { nav.page } nonmutating set { nav.page = newValue } }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<DashboardPage?>(get: { page }, set: { if let p = $0 { page = p } })) {
                ForEach(DashboardPage.groups, id: \.0) { group in
                    Section(group.0) {
                        ForEach(group.1) { p in
                            Label { Text(p.rawValue) } icon: { IconTile(symbol: p.symbol, tint: p.tint) }.tag(p)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(200)
        } detail: {
            ScrollViewReader { proxy in
                // A definite size from the space given, so the pinned banner takes its height from the
                // page's scroll area and never makes the window taller (as an ideal-size layout would).
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        // Pinned: the mode stays in view however far the page scrolls.
                        let banner = ModeBannerView.isShown(model)
                        let message = model.lastActionMessage != nil
                        let unreadable = model.batteryReadFailing
                        if banner || message || unreadable {
                            VStack(alignment: .leading, spacing: Space.s) {
                                if banner { ModeBannerView(linksToHardware: page != .hardware) }
                                // A present fault stays in view on every page.
                                if unreadable { WarningBox.batteryUnreadable }
                                if message { ActionMessageBar() }
                            }
                            .padding(.horizontal, Space.xxl).padding(.top, Space.l).padding(.bottom, Space.m)
                            .frame(maxWidth: 780, alignment: .leading)
                            .frame(maxWidth: .infinity)   // centred, as the scroll view centres the page
                            Hairline()
                        }
                        ScrollView { PageShell(page: page, pinsMessages: true) }
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                }
                    .navigationTitle(page.rawValue)
                    .onAppear { scrollToFocus(proxy) }
                    .onChange(of: nav.focusFeature) { scrollToFocus(proxy) }
                    .onChange(of: nav.focusHelper) { scrollToFocus(proxy) }
                    .onChange(of: page) {
                        if page != .hardware { nav.highlightedFeature = nil }
                        scrollToFocus(proxy)
                    }
            }
        }
        .frame(minWidth: 880, minHeight: 600)
        .reportsOnScreen()
        .tint(Theme.plateau)
        // First launch on a Mac without the helper: offer it once. Escape counts as "Not now".
        .sheet(isPresented: Binding(get: { model.helperPromptShowing },
                                    set: { if !$0 && model.helperPromptShowing { model.answerHelperPrompt(install: false) } })) {
            HelperPromptSheet(install: {
                page = .hardware
                nav.focusHelper = true
                model.answerHelperPrompt(install: true)
            }, skip: { model.answerHelperPrompt(install: false) })
        }
    }
}

extension DashboardView {
    /// Brings the requested Hardware & Safety row into view, from its group's heading, which holds the
    /// reason the group's rows share. Waits a moment so a window that has only just opened is laid out
    /// first, then tints the row (and Hardware & Safety moves VoiceOver to it).
    /// A feature that needs the helper lands on the Helper section, with its Install button;
    /// one waiting for a check lands on that check's row.
    func scrollToFocus(_ proxy: ScrollViewProxy) {
        if page == .hardware, nav.focusHelper {
            nav.focusHelper = false
            nav.highlightedFeature = nil      // first, so asking for the same place again counts as a change
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                nav.highlightedFeature = DashboardNavigation.helperID
                withAnimation(scrollAnimation) { proxy.scrollTo(DashboardNavigation.helperID, anchor: .top) }
            }
            return
        }
        guard page == .hardware, let feature = nav.focusFeature else { return }
        nav.focusFeature = nil
        nav.highlightedFeature = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let target: String
            switch model.hardwareTarget(for: feature) {
            case .helper:
                target = DashboardNavigation.helperID
                nav.highlightedFeature = target
            case .setup(let check):
                target = DashboardNavigation.setupID(check)
                nav.highlightedFeature = target
            case .feature(let name):
                let group = FeatureGrouping.groups(model.features, simulated: model.isPureSimulation, names: HardwarePage.displayName)
                    .first { $0.rows.contains { $0.name == name } }
                target = group.map { DashboardNavigation.groupID($0.id) } ?? DashboardNavigation.rowID(name)
                nav.highlightedFeature = name
            }
            withAnimation(scrollAnimation) { proxy.scrollTo(target, anchor: .top) }
        }
    }

    /// With Reduce Motion on the page jumps to the row.
    private var scrollAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.25) }
}

// MARK: - Overview

struct OverviewPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.plateauOnScreen) private var onScreen

    var body: some View {
        if let s = model.snapshot {
            VStack(alignment: .leading, spacing: Space.xl) {
                HeroSurface(tint: model.gaugeColor, padding: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.l) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                percentText(s.percent, size: 76, tint: model.gaugeColor)
                                Text(s.physicalDescription(chargerHeldOff: model.chargerShownOff, returnAsked: model.chargerReturnAsked,
                                                          macOSLoweringTo: model.macOSLoweringTo)).font(TypeScale.body).foregroundStyle(Theme.muted)
                                if let t = s.timeDescription(toFullMeaningful: model.timeToFullMeaningful, chargerHeldOff: model.chargerShownOff) { Text(t).font(TypeScale.caption).foregroundStyle(Theme.muted) }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: Space.s) {
                                model.statusChip
                                // The gauge below names the limit; here only who sets it, when that isn't Plateau.
                                if model.limitHeldByMacOS {
                                    Text("Limit set by macOS").font(TypeScale.caption).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(model.spokenReadout(s, compact: false)
                                            + " " + (model.nothingHoldsALimit ? "macOS's Charge Limit is off."
                                                     : (model.limitHeldByMacOS ? "macOS limit" : "Limit") + " \(Spoken.percent(model.limitInForce))."))
                        PlateauGauge(percent: s.percent, limit: model.limitInForce,
                                     color: model.gaugeColor, enforced: model.limitMarkHolds, editable: model.limitControlEditable, showsLimit: model.gaugeShowsLimit,
                                     range: model.limitInputRange, step: model.limitInputStep, flow: model.gaugeFlow) { model.setLimit($0) }
                            .frame(height: 56)
                            .padding(.top, Space.s)
                        if let reason = model.reasonLineUnderGauge {
                            Text(reason).font(TypeScale.body).foregroundStyle(Theme.muted)
                        }
                        // Nothing holds a limit here, so say what does, and where it's set, unless the banner above already does.
                        if model.nothingHoldsALimit, !model.updateNoticeAsksForChargeLimit {
                            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                                Text(AppModel.turnOnChargeLimit).font(TypeScale.caption).foregroundStyle(Theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Button("Battery Settings…") { model.openBatterySettings() }.plateauButton(.secondary, tint: Theme.plateau)
                                    .fixedSize()
                                    .help(AppModel.batterySettingsHelp)
                            }
                        }
                    }
                }

                PageSection(title: "Power flow") {
                    Surface {
                        PowerFlowView(snapshot: s, adapterEnabled: model.powerFlowChargerOn, chargerHeldOff: model.chargerShownOff, returnAsked: model.chargerReturnAsked)
                    }
                    if let sample = model.currentPowerSample {
                        PowerBreakdownView(sample: sample)
                    }
                    Text(model.powerFlowFootnote)
                        .font(TypeScale.footnote).foregroundStyle(Theme.muted)
                }
                // Ask the helper for power by component only while this page can be seen (rate-limited there).
                .onAppear { model.powerBreakdown.wanted = onScreen }
                .onChange(of: onScreen) { model.powerBreakdown.wanted = onScreen }
                .onDisappear { model.powerBreakdown.wanted = false }

                PageSection(title: "Battery") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.l), count: 4), alignment: .leading, spacing: Space.l) {
                        StatValue(title: "Maximum capacity", value: s.healthPercent.map { decimal($0) + "%" } ?? "–",
                                  detail: s.filteredHealthPercent.map { "Filtered " + decimal($0) + "%" }, symbol: "heart",
                                  info: s.rawCapacityExplanation(), detailInfo: s.filteredCapacityExplanation())
                        StatValue(title: "Cycle count", value: s.cycleCount.map(String.init) ?? "–", symbol: "arrow.triangle.2.circlepath")
                        StatValue(title: "Temperature", value: s.temperatureC.map { decimal($0) + " °C" } ?? "–", symbol: "thermometer.medium")
                        StatValue(title: "Gauge reading", value: s.hardwarePercent.map { decimal($0) + "%" } ?? "–",
                                  detail: "macOS shows \(s.percent)%", symbol: "gauge.with.needle")
                        StatValue(title: "Voltage", value: decimal(Double(s.voltageMV) / 1000, 2) + " V", symbol: "bolt")
                        StatValue(title: "Current", value: formatMilliamps(s.amperageMA), symbol: "waveform.path")
                        StatValue(title: "Charger", value: model.chargerShownOff ? (model.chargerReturnAsked ? "Asked back on" : "Switched off") : (s.adapterRatedWatts.map { "\(Int($0)) W" } ?? "–"),
                                  detail: model.chargerShownOff ? (model.chargerReturnAsked ? "not confirmed" : "by Plateau") : (s.adapterRatedWatts == nil ? nil : "rated"), symbol: "powerplug")
                        StatValue(title: "Energy Mode", value: model.energyModeShown.value, detail: model.energyModeShown.detail,
                                  symbol: "gauge.with.dots.needle.67percent")
                    }
                }

                PageSection(title: "Using significant energy") {
                    EnergyUsersView(monitor: model.energy)
                }
                // Read while the page can be seen, every 30 s; `top` itself takes about two seconds of CPU.
                .task(id: onScreen) {
                    while onScreen && !Task.isCancelled {
                        model.energy.refresh(now: Date())
                        try? await Task.sleep(for: .seconds(EnergyMonitor.interval))
                    }
                }

                PageSection(title: "Last 24 hours") {
                    Surface {
                        let now = Date()
                        LevelChart(samples: model.history.window(86_400, endingAt: now), dates: now.addingTimeInterval(-86_400)...now, limit: model.chartLimit, enforced: model.isEnforced)
                            .frame(height: 150)
                    }
                }
            }
        } else if !model.batteryReadFailing {
            // While reads fail, the pinned warning says so; no "Reading the battery…" under it.
            Text("Reading the battery…").font(TypeScale.body).foregroundStyle(Theme.muted)
        }
    }
}

/// Shared chart styling: one line weight, semantic colour, quiet axes.
enum ChartStyle {
    static let line = StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
    /// The size of a lone reading's dot (`SampleRun.isLone`).
    static let dot: CGFloat = 6
    /// A measurement with no state of its own (temperature, power, capacity): ink, not a status colour.
    static let neutral = Color.primary.opacity(0.75)
}

extension View {
    /// The time axis as Charts draws it, with its labels in Plateau's secondary ink: the system grey they
    /// take by themselves is about 4:1 on a light surface, under the 4.5:1 all other text keeps.
    func readableTimeAxis() -> some View {
        chartXAxis { AxisMarks { _ in AxisGridLine(); AxisTick(); AxisValueLabel().foregroundStyle(Theme.muted) } }
    }

    /// VoiceOver moves here when `row` becomes `id`: where a tile's or badge's click leads.
    @ViewBuilder func voiceOverLands(_ row: AccessibilityFocusState<String?>.Binding?, on id: String) -> some View {
        if let row { accessibilityFocused(row, equals: id) } else { self }
    }
}

struct LevelChart: View {
    let samples: [HistorySample]
    /// The time the chart covers, all of it, whatever part has samples.
    let dates: ClosedRange<Date>
    /// nil while nothing holds a limit: no rule is drawn.
    let limit: Int?
    /// Plateau or macOS holds the limit: the rule is solid. Otherwise dashed, like every "not enforced".
    var enforced = true
    /// For VoiceOver's summary: "last 24 hours", "last hour", "last week".
    var span = "last 24 hours"
    var body: some View {
        if samples.count < 2 {
            Text("Not enough history yet. Plateau records one sample a minute while it runs.")
                .font(TypeScale.caption).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart {
                // First, so the charge line draws over it where they meet at the limit.
                if let limit {
                    RuleMark(y: .value("Limit", limit))
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: enforced ? [] : [4, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            Text(enforced ? "Limit \(limit)%" : "Limit \(limit)%, not enforced").font(TypeScale.footnote).foregroundStyle(Theme.muted)
                        }
                }
                ForEach(samples.lines(over: dates.upperBound.timeIntervalSince(dates.lowerBound), of: { Double($0.percent) })) { run in
                    ForEach(run.samples) { s in
                        AreaMark(x: .value("Time", s.timestamp), y: .value("Charge", s.percent), series: .value("Run", run.id), stacking: .unstacked)
                            .foregroundStyle(LinearGradient(colors: [Theme.plateau.opacity(0.3), Theme.plateau.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Time", s.timestamp), y: .value("Charge", s.percent), series: .value("Run", run.id))
                            .foregroundStyle(Theme.plateau)
                            .lineStyle(ChartStyle.line)
                        if run.isLone {
                            PointMark(x: .value("Time", s.timestamp), y: .value("Charge", s.percent))
                                .foregroundStyle(Theme.plateau).symbolSize(ChartStyle.dot)
                        }
                    }
                }
            }
            .chartXScale(domain: dates)
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%").foregroundStyle(Theme.muted) } } }
            .readableTimeAxis()
            .accessibilityLabel("Battery level chart")
            .accessibilityValue(Spoken.chart("Charge", span: span, values: samples.map { Double($0.percent) }, unit: "percent")
                                + (limit.map { " Limit \(Spoken.percent($0))\(enforced ? "" : ", not enforced")." } ?? ""))
        }
    }
}
