import SwiftUI

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let text = model.menuBarStyle.text(for: model.snapshot, toFullMeaningful: model.timeToFullMeaningful)
        HStack(spacing: 3) {
            // The simulator's flask always shows, so pretend data is never mistaken for real.
            if model.readingLost && !model.isPureSimulation {
                // Never the last mode's symbol over a reading that's gone. The simulator's
                // flask comes first: its reading is there.
                Image(systemName: "exclamationmark.triangle")
            } else if model.isPureSimulation || model.menuBarStyle.showsIcon(text: text) {
                Image(systemName: model.isPureSimulation ? "flask" : model.statusSymbol)
            }
            if let text { Text(text).monospacedDigit() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.menuBarSpoken)
        // The right-click menu (AppKit) opens the dashboard through this.
        .onAppear { DashboardOpener.open = { page in openDashboard(openWindow, page: page) } }
        // The first-launch helper offer is a sheet on the dashboard; this label is the one view that
        // exists at launch, so it opens the window.
        .onChange(of: model.helperPromptShowing, initial: true) { _, showing in
            if showing { openDashboard(openWindow) }
        }
    }
}

extension AppModel {
    /// Status chip shared by the popover and the dashboard.
    @ViewBuilder var statusChip: some View {
        if isEnforced {
            Chip(text: statusTitle, color: statusColor, symbol: statusSymbol, filled: statusIsActive)
        } else {
            Chip(text: "Not enforced", color: Theme.slate, symbol: "circle.dashed", dashed: true)
        }
    }

    /// The readout and its status chip as one sentence for VoiceOver.
    func spokenReadout(_ s: BatterySnapshot, compact: Bool) -> String {
        Spoken.readout(percent: s.percent, state: isEnforced ? statusTitle : "Not enforced",
                       physical: s.physicalDescription(chargerHeldOff: chargerShownOff, returnAsked: chargerReturnAsked, compact: compact,
                                                      macOSLoweringTo: macOSLoweringTo),
                       time: s.timeDescription(toFullMeaningful: timeToFullMeaningful, chargerHeldOff: chargerShownOff))
    }

    /// Plateau's colours are for what Plateau is doing; what merely happens is slate (charging stays meadow).
    var statusColor: Color {
        switch observed {
        case nil: return Theme.color(displayMode)
        case .charging?: return Theme.meadow
        case .onBattery?, .notCharging?, .batteryAssisting?, .comingDown?: return Theme.slate
        }
    }

    var statusSymbol: String {
        switch observed {
        case nil: return Theme.symbol(displayMode)
        case .charging?: return Theme.symbol(.charging)
        case .onBattery?: return Theme.symbol(.onBattery)
        case .notCharging?: return "minus.circle"
        case .batteryAssisting?: return "arrow.down.right.circle"
        case .comingDown?: return "arrow.down.to.line"
        }
    }

    var gaugeColor: Color { isEnforced ? statusColor : Theme.slate }

    /// What to do about an unreadable battery, said in the same warning.
    static let batteryUnreadableAdvice = "Plateau keeps trying. If it lasts, restart the Mac."
}

/// How much control Plateau has, stated on every screen so simulation is never mistaken for control.
struct ModeBannerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.plateauRenderAsNormalMode) private var asNormal
    @Environment(\.openWindow) private var openWindow
    /// Off on Hardware & Safety itself, where the link would lead nowhere.
    var linksToHardware = true

    /// Whether a banner shows at all: pretend data, a macOS update to check for, or nothing Plateau can change.
    @MainActor static func isShown(_ model: AppModel) -> Bool {
        model.isPureSimulation || model.previewProbe != nil || model.macOSUpdateNotice != nil
            || (!model.canUse(.chargeLimit) && !model.canUse(.discharge))
    }

    var body: some View {
        if model.isPureSimulation {
            ModeBanner(symbol: "flask", title: "Simulation", color: Theme.dusk,
                       message: "Not connected to this Mac's battery. Every reading and action here is pretend.")
        } else if model.previewProbe != nil && !asNormal {
            ModeBanner(symbol: "flask", title: "Preview of this Mac", color: Theme.dusk,
                       message: "This Mac's real hardware findings with pretend battery readings. Nothing is controlled.")
        } else if let notice = model.macOSUpdateNotice {
            macOSUpdated(notice)
        } else if !model.canUse(.chargeLimit) && !model.canUse(.discharge) {
            monitoringOnly(model.helperSetupShown(asNormal: asNormal))
        }
    }

    /// After a macOS update: the person's one step as a button, or a link to the checks Plateau runs itself.
    @ViewBuilder private func macOSUpdated(_ notice: MacOSUpdateNotice) -> some View {
        if notice.needsChargeLimit {
            ActionBanner(symbol: Self.updateSymbol, title: notice.title, message: notice.message,
                         action: ("Battery Settings…", { model.openBatterySettings() }), help: AppModel.batterySettingsHelp)
        } else {
            ModeBanner(symbol: Self.updateSymbol, title: notice.title, color: Theme.slate, message: notice.message,
                       link: linksToHardware ? ("See the checks in Hardware & Safety", { openDashboard(openWindow, page: .hardware, helper: true) }) : nil,
                       note: linksToHardware ? nil : "The checks are below, under Setting up on this Mac.")
        }
    }
    private static let updateSymbol = "gearshape.arrow.triangle.2.circlepath"

    /// What keeps Plateau to monitoring, and the one action that ends it, right here.
    @ViewBuilder private func monitoringOnly(_ setup: HelperSetupState) -> some View {
        let held = model.limitHeldByMacOS ? "macOS's own Charge Limit is set to \(model.limitInForce)%. " : ""
        switch setup {
        case .notInstalled:
            helperBanner(held + "Plateau reads the battery and changes nothing until its helper is installed.",
                         action: "Install helper…", .install, note: "Install it below, under Helper.")
        case .stopped:
            helperBanner(held + "Plateau's helper is stopped, so Plateau changes nothing.",
                         action: "Start helper…", .start, note: "Start it below, under Helper.")
        case .differentCode:
            helperBanner(held + model.otherVersionWords,
                         action: "Update helper…", .update, note: "Update it below, under Helper.")
        case .running:
            ModeBanner(symbol: "eye", title: "Monitoring only", color: Theme.slate,
                       message: held + model.chargingWaitWords,
                       link: linksToHardware ? ("See the checks in Hardware & Safety", { openDashboard(openWindow, page: .hardware, helper: true) }) : nil,
                       note: linksToHardware ? nil : "The checks are below, under Setting up on this Mac.")
        case .notAdmin:
            ModeBanner(symbol: "eye", title: "Monitoring only", color: Theme.slate, message: held + HelperClient.adminsOnly)
        case .unused:
            ModeBanner(symbol: "eye", title: "Monitoring only", color: Theme.slate,
                       message: held + "Plateau reads the battery and changes nothing.",
                       link: linksToHardware ? ("See why in Hardware & Safety", { openDashboard(openWindow, page: .hardware) }) : nil)
        }
    }

    /// The banner's one action, as a button; on Hardware & Safety, where the Helper section's own button
    /// is just below, a note pointing at it instead of a second, identical button.
    @ViewBuilder private func helperBanner(_ message: String, action title: String, _ action: HelperAction, note: String) -> some View {
        if linksToHardware {
            ActionBanner(message: message, action: (title, { helper(action) }), busy: model.helperActionRunning != nil)
        } else {
            ModeBanner(symbol: "eye", title: "Monitoring only", color: Theme.slate, message: message, note: note)
        }
    }

    /// Opens Hardware & Safety at the Helper section, where the action's progress and result show, and
    /// runs it there (macOS asks for the password; nothing runs if something blocks it, and the section
    /// says why).
    private func helper(_ action: HelperAction) {
        openDashboard(openWindow, page: .hardware, helper: true)
        model.performHelperAction(action)
    }
}

/// The mode banner's look, with a button where its link would be: Monitoring only with the button that
/// ends it (Install, Start or Update the helper), and a macOS update that needs a step from the person.
private struct ActionBanner: View {
    var symbol = "eye"
    var title = "Monitoring only"
    let message: String
    let action: (title: String, run: () -> Void)
    /// A helper action is already running: the button waits.
    var busy = false
    var help = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink(Theme.slate))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(TypeScale.heading).foregroundStyle(Theme.ink(Theme.slate))
                Text(message).font(TypeScale.caption).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                Button(action.title, action: action.run)
                    .plateauButton(.primary)
                    .fixedSize()
                    .disabled(busy)
                    .help(help)
                    .padding(.top, Space.xs)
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
        // The button stays its own element, so VoiceOver can press it.
        .accessibilityElement(children: .contain)
    }
}

/// Opens the dashboard, optionally on a page. Shared by the popover and the app's ⌘, command.
/// `helper`: Hardware & Safety scrolls to its Helper section.
@MainActor
func openDashboard(_ openWindow: OpenWindowAction, page: DashboardPage? = nil, feature: String? = nil, helper: Bool = false) {
    if let page { DashboardNavigation.shared.page = page }
    if let feature { DashboardNavigation.shared.focusFeature = feature }
    if helper { DashboardNavigation.shared.focusHelper = true }
    openWindow(id: "dashboard")
    NSApp.activate(ignoringOtherApps: true)
}

struct PopoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.plateauRenderAsNormalMode) private var asNormal
    @Environment(\.plateauPopoverHeightCap) private var renderCap

    /// The popover grows to fit the screen, up to `tallest`; past that the middle scrolls and the
    /// banner and footer stay put. Screenshots use a fixed cap so they don't depend on the screen.
    static let tallest: CGFloat = 900
    static let shortest: CGFloat = 480
    static let renderHeightCap: CGFloat = 640
    private var maxHeight: CGFloat {
        if let renderCap { return renderCap }
        let screen = NSScreen.main?.visibleFrame.height ?? Self.renderHeightCap
        return max(Self.shortest, min(Self.tallest, screen - 48))
    }

    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _contentHeight = State<CGFloat>(initialValue: 0)
    private var contentHeight: CGFloat { get { _contentHeight.wrappedValue } nonmutating set { _contentHeight.wrappedValue = newValue } }
    private let _bannerHeight = State<CGFloat>(initialValue: 0)
    private var bannerHeight: CGFloat { get { _bannerHeight.wrappedValue } nonmutating set { _bannerHeight.wrappedValue = newValue } }
    private let _footerHeight = State<CGFloat>(initialValue: 0)
    private var footerHeight: CGFloat { get { _footerHeight.wrappedValue } nonmutating set { _footerHeight.wrappedValue = newValue } }
    /// Where each block of the middle ends, from its top: the visible part stops only between blocks.
    private let _blockBottoms = State<[CGFloat]>(initialValue: [])
    private var blockBottoms: [CGFloat] { get { _blockBottoms.wrappedValue } nonmutating set { _blockBottoms.wrappedValue = newValue } }

    /// Room left for the scrolling middle once the banner, footer, padding and gaps are placed.
    private var scrollHeight: CGFloat {
        // Gaps: banner, middle, hairline, footer (the hairline only shows when the middle overflows,
        // and is counted always so the height doesn't jump when it appears).
        let gaps = Space.m * (bannerHeight > 0 ? 3 : 2) + 1
        let room = maxHeight - 2 * Space.l - gaps - bannerHeight - footerHeight
        guard contentHeight > room else { return max(80, contentHeight) }
        // Stop between blocks, so an action tile (say) never shows cut in half. leading 1: the middle's
        // outline padding above the first block.
        return max(80, ScrollFit.visibleHeight(blockBottoms: blockBottoms, room: room, leading: 1, gap: Space.s))
    }

    private var overflows: Bool { contentHeight > scrollHeight + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Group {
                if let f = model.setupCheckRunning, !model.simulation || asNormal {
                    SetupBannerView(feature: f)
                } else {
                    ModeBannerView()
                }
            }
            .background(HeightReader { bannerHeight = $0 })
            ScrollView(.vertical) {
                middle
                    .padding(.vertical, 1)   // keeps surface outlines clear of the clip edge
                    .background(HeightReader { contentHeight = $0 })
            }
            .scrollIndicators(overflows ? .automatic : .never)
            .frame(height: scrollHeight)
            // When the middle scrolls, its lower edge fades and a hairline sits over the footer, so it's
            // clear there's more below.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    // Only over the gap after the last whole block, so nothing visible is faded.
                    LinearGradient(colors: [.black, .black.opacity(overflows ? 0.15 : 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: overflows ? Space.s : 0)
                }
            }
            if overflows { Hairline() }
            footer
                .background(HeightReader { footerHeight = $0 })
        }
        .padding(Space.l)
        .frame(width: 348)
        // Opaque, so the glass can't take on a light page behind it and wash out the text.
        .background(Theme.backdrop)
        .tint(Theme.plateau)
        .environment(\.plateauSimulated, model.isPureSimulation)
    }

    private var middle: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if let s = model.snapshot {
                hero(s).reportsBlockBottom()
                if model.batteryReadFailing {
                    // A failed read is a fault, not a charger warning: the slate triangle, as when the reading is gone.
                    WarningBox(lines: [AppModel.batteryUnreadableNotice], color: Theme.slate, symbol: "exclamationmark.triangle").reportsBlockBottom()
                }
                WarningBox(lines: model.warnings.filter { $0 != AppModel.batteryUnreadableNotice }).reportsBlockBottom()
                NoticeBox(lines: model.notices).reportsBlockBottom()
                ActionMessageBar().reportsBlockBottom()
                ForEach(model.popoverLayout.visibleSections.filter { !(limitJoinsReadout && $0 == .limit) }, id: \.self) { section in
                    self.section(section, s).reportsBlockBottom()
                }
            } else if model.batteryReadFailing {
                // No reading, and the reads are failing: say so, rather than "Reading the battery…" forever.
                // A present fault, so solid, not the dashed "can't do right now".
                WarningBox.batteryUnreadable.reportsBlockBottom()
                ActionMessageBar().reportsBlockBottom()   // e.g. what was stopped when the reading went
            } else {
                Text("Reading the battery…").font(TypeScale.body).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .coordinateSpace(name: Self.middleSpace)
        .onPreferenceChange(BlockBottomsKey.self) { blockBottoms = $0 }
    }

    static let middleSpace = "popoverMiddle"

    @ViewBuilder
    private func section(_ section: PopoverLayout.Section, _ s: BatterySnapshot) -> some View {
        switch section {
        case .limit:
            Surface(padding: Space.m) { limitContent(s) }
        case .actions:
            VStack(alignment: .leading, spacing: Space.m) {
                actions(s)
                pauseRow
            }
        case .keepAwake:
            keepAwakeRow
        case .powerFlow:
            Surface(padding: Space.m) {
                PowerFlowView(snapshot: s, adapterEnabled: model.powerFlowChargerOn, chargerHeldOff: model.chargerShownOff, returnAsked: model.chargerReturnAsked, compact: true)
            }
        case .stats:
            stats(s)
        case .history:
            Surface(padding: Space.m) {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("Last 24 hours").font(TypeScale.heading)
                    let now = Date()
                    LevelChart(samples: model.history.window(86_400, endingAt: now), dates: now.addingTimeInterval(-86_400)...now, limit: model.chartLimit, enforced: model.isEnforced)
                        .frame(height: 80)
                }
            }
        }
    }

    /// The limit gauge sits on the readout's surface when it's the first section (the default), so the
    /// charge, its status and where charging stops read as one instrument, as on Overview. Moved or
    /// hidden, the readout keeps a surface of its own.
    private var limitJoinsReadout: Bool { model.popoverLayout.visibleSections.first == .limit }

    private func hero(_ s: BatterySnapshot) -> some View {
        HeroSurface(tint: model.gaugeColor, padding: Space.m) {
            VStack(alignment: .leading, spacing: Space.m) {
                readout(s)
                if limitJoinsReadout {
                    Hairline()
                    limitContent(s)
                }
            }
        }
    }

    private func limitContent(_ s: BatterySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            limitRow
            PlateauGauge(percent: s.percent, limit: model.limitInForce,
                         color: model.gaugeColor, enforced: model.limitMarkHolds, editable: model.limitControlEditable, showsLimit: model.gaugeShowsLimit,
                         range: model.limitInputRange, step: model.limitInputStep, flow: model.gaugeFlow) { model.setLimit($0) }
                .frame(height: 52)
                .padding(.top, Space.xs)
            if let reason = model.reasonLineUnderGauge {
                Text(reason).font(TypeScale.caption).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Nothing holds a limit here; say what would, and where, unless the banner above already does.
            if model.nothingHoldsALimit, !model.updateNoticeAsksForChargeLimit {
                Text(AppModel.turnOnChargeLimitShort).font(TypeScale.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func readout(_ s: BatterySnapshot) -> some View {
        // The status sits beside the percentage only, so the lines under it have the whole width.
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top) {
                percentText(s.percent, size: 46, tint: model.gaugeColor)
                Spacer()
                model.statusChip
                    .padding(.top, Space.s)
            }
            Text(s.physicalDescription(chargerHeldOff: model.chargerShownOff, returnAsked: model.chargerReturnAsked, compact: true,
                                      macOSLoweringTo: model.macOSLoweringTo)).font(TypeScale.caption).foregroundStyle(Theme.muted)
            if let t = s.timeDescription(toFullMeaningful: model.timeToFullMeaningful, chargerHeldOff: model.chargerShownOff) {
                Text(t).font(TypeScale.caption).foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.spokenReadout(s, compact: true))
    }

    /// A row, not a fourth tile: four don't fit side by side, and a running pause says where it holds.
    private var pauseRow: some View {
        let paused = model.controller.pausedAt
        let why = paused == nil ? model.pauseBlocker : nil
        let explains = paused == nil && model.explainingFeature(.pause) != nil
        return HStack(spacing: Space.s) {
            Image(systemName: paused != nil ? "pause.circle.fill" : "pause.circle")
                .foregroundStyle(paused != nil ? AnyShapeStyle(Theme.ink(Theme.plateau)) : AnyShapeStyle(Theme.muted))
                .accessibilityHidden(true)
            Text(model.pauseTitle).font(TypeScale.heading).lineLimit(1)
            Spacer(minLength: Space.s)
            if let caption = why?.short ?? model.pauseHint, !explains { BlockerCaption(text: caption) }
            PauseButton(blocker: why, explains: explains) { tap(paused == nil ? .pause : .resume) }
        }
    }

    private var keepAwakeRow: some View {
        HStack(spacing: Space.s) {
            Image(systemName: model.sleepControl.isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
                .foregroundStyle(model.sleepControl.isOn ? AnyShapeStyle(Theme.ink(Theme.plateau)) : AnyShapeStyle(Theme.muted))
                .accessibilityHidden(true)
            Text("Keep awake").font(TypeScale.heading)
            Spacer()
            KeepAwakeMenu()
        }
    }

    private var limitRow: some View {
        HStack(spacing: Space.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Charge limit").font(TypeScale.heading)
                if let source = model.limitSource {
                    Text(source).font(TypeScale.footnote).foregroundStyle(Theme.muted)
                }
            }
            Spacer()
            if model.canSetMacOSLimit {
                Text("\(model.limitInForce)%").font(TypeScale.smallValue)
                Stepper("Charge limit", value: Binding(get: { model.limitInForce }, set: { model.setLimit($0) }),
                        in: LimitInput.macOSRange, step: 5)
                    .labelsHidden()
                    .help("macOS's own Charge Limit, set through Plateau's helper (\(LimitInput.macOSRange.lowerBound)% to 100%)")
            } else if model.limitHeldByMacOS || model.nothingHoldsALimit {
                // Read-only: macOS holds the limit, or nothing does until Charge Limit is turned on there.
                Text(model.nothingHoldsALimit ? "Off" : "\(model.limitInForce)%").font(TypeScale.smallValue)
                if !model.updateNoticeAsksForChargeLimit {
                    Button("Battery Settings…") { model.openBatterySettings() }.plateauButton(.secondary, tint: Theme.plateau)
                        .fixedSize()
                        .help(AppModel.batterySettingsHelp)
                }
            } else if !model.limitControlEditable {
                // Nothing Plateau may change holds a limit (macOS's not read yet): the value, no control.
                Text("\(model.settings.chargeLimit)%").font(TypeScale.smallValue)
            } else {
                Text("\(model.settings.chargeLimit)%").font(TypeScale.smallValue)
                Stepper("Charge limit", value: Binding(get: { model.settings.chargeLimit }, set: { model.setLimit($0) }),
                        in: ChargeSettings.limitRange, step: 5)
                    .labelsHidden()
            }
        }
    }

    private func actions(_ s: BatterySnapshot) -> some View {
        let c = model.controller
        let dischargeWhy = model.dischargeBlocker
        let topUpWhy = model.topUpBlocker
        let calibrateWhy = model.calibrationBlocker
        return HStack(spacing: Space.s) {
            // A running automatic discharge can be stopped here too; stopping it switches the setting off, and says so.
            if c.manualDischargeTarget != nil || model.automaticDischargeRunning {
                ActionTile(title: "Stop discharge", symbol: "stop.circle", tint: Theme.ochre) { model.stopDischarge() }
            } else if !model.settings.automaticDischarge {
                ActionTile(title: "Discharge", symbol: "arrow.down.right.circle", tint: Theme.ochre,
                           caption: "To \(model.limitInForce)%",
                           disabled: dischargeWhy != nil, disabledReason: dischargeWhy?.full, disabledCaption: dischargeWhy?.short,
                           explains: model.explainingFeature(.discharge) != nil) { tap(.discharge) }
            }
            ActionTile(title: c.topUpActive ? "Stop top up" : "Top up", symbol: c.topUpActive ? "stop.circle" : "arrow.up.to.line", tint: Theme.meadow,
                       caption: c.topUpActive ? nil : "To 100%",
                       disabled: !c.topUpActive && topUpWhy != nil, disabledReason: topUpWhy?.full, disabledCaption: topUpWhy?.short,
                       explains: !c.topUpActive && model.explainingFeature(.topUp) != nil) { tap(c.topUpActive ? .stopTopUp : .topUp) }
            if c.calibration != nil {
                ActionTile(title: "Stop calibration", symbol: "stop.circle", tint: Theme.dusk) { model.stopCalibration() }
            } else {
                ActionTile(title: "Calibrate", symbol: "dial.medium", tint: Theme.dusk,
                           disabled: calibrateWhy != nil, disabledReason: calibrateWhy?.full, disabledCaption: calibrateWhy?.short,
                           explains: model.explainingFeature(.calibrate) != nil) { tap(.calibrate) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A tile click: the model runs it or names the Hardware & Safety row that says why it can't.
    private func tap(_ action: AppModel.QuickAction) {
        if case let .explain(feature) = model.tap(action) { openDashboard(openWindow, page: .hardware, feature: feature) }
    }

    private func stats(_ s: BatterySnapshot) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: Space.m, verticalSpacing: Space.m) {
            GridRow {
                StatValue(title: "Maximum capacity", value: s.healthPercent.map { decimal($0) + "%" } ?? "–",
                          detail: s.filteredHealthPercent.map { "Filtered " + decimal($0) + "%" }, symbol: "heart",
                          info: s.rawCapacityExplanation(), detailInfo: s.filteredCapacityExplanation())
                StatValue(title: "Cycle count", value: s.cycleCount.map(String.init) ?? "–", symbol: "arrow.triangle.2.circlepath")
            }
            GridRow {
                StatValue(title: "Temperature", value: s.temperatureC.map { decimal($0) + " °C" } ?? "–", symbol: "thermometer.medium")
                StatValue(title: "Battery power", value: formatWatts(s.batteryPowerW),
                          detail: "\(formatMilliamps(s.amperageMA)) at \(decimal(Double(s.voltageMV) / 1000, 2)) V", symbol: "bolt.horizontal")
            }
        }
    }

    /// Short enough for the footer; the full status is the tooltip and on Hardware & Safety.
    private var footerStatus: String {
        if model.simulation && !asNormal { return "" }   // the banner above already says so
        if model.helperShownConnected { return "Helper connected" }
        switch model.helper {
        case .notInstalled, .connected: return "No helper"
        case .error: return "Helper problem"
        case .incompatible: return "Update helper"
        }
    }

    /// The helper's state as the footer shows it (a render drawn as normal mode has no helper to ask).
    private var footerHelper: HelperConnection { model.helperShownConnected ? .connected : model.helper }

    private var footer: some View {
        HStack(spacing: Space.s) {
            Button("Dashboard") { openDashboard(openWindow) }
                .plateauButton(.quiet)
                .fixedSize()
                .help("Open the dashboard")
            Spacer(minLength: 0)
            if footerStatus.isEmpty {
                Text("").accessibilityHidden(true)
            } else {
                // Straight to the Helper section, where Install (or Start, or Update) is.
                Button { openDashboard(openWindow, page: .hardware, helper: true) } label: {
                    Text(footerStatus)
                        .font(TypeScale.footnote)
                        .foregroundStyle(footerHelper == .connected ? Theme.muted : Theme.ink(Theme.slate))
                        .underline(footerHelper != .connected, color: Theme.line(Theme.slate, 0.6))
                        .lineLimit(1).truncationMode(.tail)
                }
                .buttonStyle(.plain)
                .help("\(footerHelper.label.withoutFullStop). Click for Hardware & Safety.")
                .accessibilityLabel(footerHelper.label)
                .accessibilityHint("Opens Hardware & Safety at Helper")
            }
            Spacer(minLength: 0)
            Button { openDashboard(openWindow, page: .settings) } label: { Image(systemName: "gearshape") }
                .plateauButton(.quiet)
                .keyboardShortcut(",", modifiers: .command)
                .help("Settings (⌘,)")
                .accessibilityLabel("Settings")
            Button("Quit") { NSApp.terminate(nil) }
                .plateauButton(.quiet)
                .fixedSize()
                .keyboardShortcut("q", modifiers: .command)
                .help("Quit Plateau (⌘Q)")
        }
    }
}

/// Each block of the popover's middle reports where it ends, so the visible part can stop between them.
private struct BlockBottomsKey: PreferenceKey {
    static let defaultValue: [CGFloat] = []
    static func reduce(value: inout [CGFloat], nextValue: () -> [CGFloat]) { value += nextValue() }
}

private extension View {
    func reportsBlockBottom() -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: BlockBottomsKey.self, value: [g.frame(in: .named(PopoverView.middleSpace)).maxY])
        })
    }
}

/// Reports a view's height (used to size the popover's scrolling middle).
struct HeightReader: View {
    let onChange: (CGFloat) -> Void
    var body: some View {
        GeometryReader { g in
            Color.clear
                .onAppear { onChange(g.size.height) }
                .onChange(of: g.size.height) { _, h in onChange(h) }
        }
    }
}
