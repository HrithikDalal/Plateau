import SwiftUI

// MARK: - The plateau gauge (the one bold element)

/// Battery level as a bar with a labelled target tick at the charge limit. When Plateau's intent isn't
/// enforced, the tick is dashed (the notice says why; the gauge doesn't repeat it). Drag along the bar to
/// move the limit; a plain click does nothing. Drag and VoiceOver offer only `range`, the limits that can
/// actually be set in this state, in steps of `step`.
struct PlateauGauge: View {
    let percent: Int
    let limit: Int
    let color: Color
    var enforced = true
    var editable = true
    /// False where nothing holds a limit: no mark, no label, and VoiceOver names none.
    var showsLimit = true
    var range: ClosedRange<Int> = ChargeSettings.limitRange
    var step = 1
    /// Energy moving into the battery (charging) or out of it (a discharge Plateau runs): a slow
    /// highlight drifts along the fill that way. Nothing moves with Reduce Motion on.
    var flow: GaugeFlow = .none
    var onLimitChange: (Int) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let labelHeight: CGFloat = 20
    static let bandSpace: CGFloat = 4
    /// Movement needed before a press counts as a drag, so a stray click never sets the limit.
    static let dragThreshold: CGFloat = 4

    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _dragLimit = State<Int?>(initialValue: nil)
    private var dragLimit: Int? { get { _dragLimit.wrappedValue } nonmutating set { _dragLimit.wrappedValue = newValue } }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let barTop = Self.labelHeight
            let barH = max(8, geo.size.height - Self.labelHeight - Self.bandSpace)
            let shown = dragLimit ?? limit
            let x = { (p: Int) in CGFloat(p) / 100 * w }
            // The tick stays primary in both states, so it never disappears into a slate fill; dashed
            // says "not enforced". The label uses a darkened slate (7:1) when not enforced.
            let labelColor: Color = enforced ? .primary : Theme.ink(Theme.slate)
            ZStack(alignment: .topLeading) {
                // Track and fill.
                Capsule().fill(Theme.primary(0.08, increasedAlpha: 0.2))
                    .frame(width: w, height: barH).offset(y: barTop)
                StrataFill(color: color, flow: reduceMotion ? .none : flow)
                    .frame(width: max(barH, x(percent)), height: barH).offset(y: barTop)
                // The limit: a handle where it can be dragged, otherwise a plain tick. Dashed when
                // not enforced, in both forms.
                if !showsLimit {
                    EmptyView()
                } else if editable {
                    Capsule().fill(Theme.handleFill)
                        .overlay(Capsule().strokeBorder(Color.primary, style: StrokeStyle(lineWidth: 2, dash: enforced ? [] : [3, 2.5])))
                        .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
                        .frame(width: 9, height: barH + 8)
                        .offset(x: x(shown) - 4.5, y: barTop - 4)
                } else {
                    TickShape()
                        .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: enforced ? [] : [3, 2.5]))
                        .frame(width: 2, height: barH + 6)
                        .offset(x: x(shown) - 1, y: barTop - 3)
                }
                if showsLimit {
                Text("Limit \(shown)%")
                    .font(TypeScale.label)
                    .foregroundStyle(labelColor)
                    .fixedSize()
                    .alignmentGuide(.leading) { [tickX = x(shown)] d in
                        // Centre on the tick, but keep the label inside the gauge.
                        let ideal = tickX - d.width / 2
                        return -min(max(0, ideal), max(0, w - d.width))
                    }
                }
            }
            .frame(width: w, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(editable ? DragGesture(minimumDistance: Self.dragThreshold)
                .onChanged { v in
                    dragLimit = LimitInput.snap(Double(v.location.x / w * 100), range: range, step: step)
                }
                .onEnded { _ in
                    if let d = dragLimit, d != limit { onLimitChange(d) }
                    dragLimit = nil
                } : nil)
            .help(editable ? "Drag along the bar to change the limit (\(range.lowerBound)% to \(range.upperBound)%)" : "")
            .accessibilityElement()
            .accessibilityLabel("Charge limit gauge")
            .accessibilityValue(showsLimit ? "Limit \(shown) percent\(enforced ? "" : ", not enforced"). Battery \(percent) percent."
                                : "No charge limit. Battery \(percent) percent.")
            .modifier(AdjustableLimit(enabled: editable, limit: limit, range: range, step: step, onLimitChange: onLimitChange))
            .accessibilityHint(Spoken.gaugeHint(editable: editable, range: range))
            // Keyboard: Tab reaches the gauge when it can be changed; left and right move the limit a step.
            .focusable(editable)
            .onMoveCommand { direction in
                guard editable else { return }
                let by = direction == .left ? -step : (direction == .right ? step : 0)
                guard by != 0 else { return }
                let next = LimitInput.snap(Double(limit + by), range: range, step: step)
                if next != limit { onLimitChange(next) }
            }
        }
    }
}

/// VoiceOver's increment and decrement, only when the limit can be changed, and only within `range`.
private struct AdjustableLimit: ViewModifier {
    let enabled: Bool
    let limit: Int
    let range: ClosedRange<Int>
    let step: Int
    let onLimitChange: (Int) -> Void

    func body(content: Content) -> some View {
        if enabled {
            let by = max(step, 5)
            content.accessibilityAdjustableAction { dir in
                switch dir {
                case .increment: onLimitChange(LimitInput.snap(Double(limit + by), range: range, step: step))
                case .decrement: onLimitChange(LimitInput.snap(Double(limit - by), range: range, step: step))
                @unknown default: break
                }
            }
        } else {
            content
        }
    }
}

/// The gauge's fill: the state colour, lit from above. While energy flows, a soft highlight drifts
/// along it, and rests while nobody can see the window.
private struct StrataFill: View {
    let color: Color
    let flow: GaugeFlow
    @Environment(\.plateauOnScreen) private var onScreen

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            ZStack(alignment: .topLeading) {
                Capsule().fill(color)
                // Light from above: brighter along the top, settling to the full colour at the base.
                Capsule().fill(LinearGradient(stops: [.init(color: .white.opacity(0.28), location: 0),
                                                      .init(color: .white.opacity(0.06), location: 0.55),
                                                      .init(color: .black.opacity(0.06), location: 1)],
                                              startPoint: .top, endPoint: .bottom))
                    .frame(height: h)
                if flow != .none {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !onScreen)) { t in
                        let period = 2.6
                        let phase = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                        let p = flow == .into ? phase : 1 - phase
                        let band = max(24, geo.size.width * 0.28)
                        LinearGradient(colors: [.white.opacity(0), .white.opacity(0.35), .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                            .frame(width: band)
                            .offset(x: -band + (geo.size.width + band) * p)
                            // The full fill's size, so the clip below is the fill's capsule and the band
                            // travels its whole length (clipped to the band's own width, it never moved).
                            .frame(width: geo.size.width, height: h, alignment: .leading)
                    }
                    .clipShape(Capsule())
                    .allowsHitTesting(false)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct TickShape: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        }
    }
}

// MARK: - Containers

/// A surface holds a live instrument (readout, gauge, power flow, chart). Nothing else gets one.
struct Surface<Content: View>: View {
    var padding: CGFloat = Space.l
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.surfaceRadius).fill(Theme.surfaceFill))
            .overlay(RoundedRectangle(cornerRadius: Theme.surfaceRadius).strokeBorder(Theme.surfaceStroke))
    }
}

/// The readout's surface (popover and Overview): a `Surface` washed in the state colour, strongest at
/// the top leading corner. The colour is the status chip's, so it means the same thing.
struct HeroSurface<Content: View>: View {
    let tint: Color
    var padding: CGFloat = Space.l
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.surfaceRadius).fill(Theme.surfaceFill)
                    RoundedRectangle(cornerRadius: Theme.surfaceRadius)
                        .fill(LinearGradient(colors: [tint.opacity(Palette.heroWashStart), tint.opacity(Palette.heroWashEnd)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    ContourField(tint: tint)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.surfaceRadius))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: Theme.surfaceRadius).strokeBorder(Theme.line(tint, 0.45), lineWidth: 1.5))
    }
}

/// The readout's signature: contour lines of a plateau, as on a topographic map, rising
/// from the top trailing corner in the state colour. Every fourth line is an index contour, drawn
/// heavier. Decoration only: hidden from VoiceOver, faint enough that text over it keeps its contrast,
/// fading out under the numbers, and left out with Increase Contrast.
struct ContourField: View {
    let tint: Color
    var rings = 18
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if contrast != .increased {
            Canvas { ctx, size in
                let centre = CGPoint(x: size.width * 0.88, y: size.height * 0.02)
                let reach = max(size.width, size.height * 1.5) * 0.95
                let gap = reach / CGFloat(rings + 1)
                for k in 1...rings {
                    let r0 = gap * CGFloat(k)
                    var path = Path()
                    let steps = 240
                    for i in 0...steps {
                        let t = Double(i) / Double(steps) * 2 * .pi
                        let kk = Double(k)
                        let wobble = 1 + 0.08 * sin(3 * t + kk * 0.9) + 0.05 * sin(5 * t - kk * 0.45) + 0.02 * sin(11 * t + kk)
                        let r = r0 * CGFloat(wobble)
                        let p = CGPoint(x: centre.x + r * CGFloat(cos(t)) * 1.35, y: centre.y + r * CGFloat(sin(t)))
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    path.closeSubpath()
                    let index = k % 4 == 0
                    let fade = 1 - Double(k) / Double(rings + 3)
                    ctx.stroke(path, with: .color(tint.opacity((index ? 0.42 : 0.24) * (0.4 + 0.6 * fade))),
                               lineWidth: index ? 1.6 : 0.9)
                }
            }
            .mask(LinearGradient(stops: [.init(color: .black.opacity(0.15), location: 0),
                                         .init(color: .black.opacity(0.55), location: 0.35),
                                         .init(color: .black, location: 0.75)],
                                 startPoint: .leading, endPoint: .trailing))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The battery level in the display voice: the number heavy, the "%" smaller in the state's ink.
/// One Text, so it reads as "52%" wherever it's spoken or copied.
func percentText(_ percent: Int, size: CGFloat, tint: Color) -> Text {
    let number = Text("\(percent)").font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
    let sign = Text("%").font(.system(size: size * 0.5, weight: .heavy, design: .rounded)).foregroundStyle(Theme.ink(tint))
    return Text("\(number)\(sign)")
}

/// A page's coloured icon: a rounded square in its colour with a white symbol, as in System Settings.
/// The colour is that of the feature the page owns (see `DashboardPage.tint`).
struct IconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 20
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26)
            .fill(LinearGradient(colors: [tint, Theme.strong(tint)], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.52, weight: .semibold)).foregroundStyle(.white))
            .accessibilityHidden(true)
    }
}

/// A flat page section: heading, optional accessory, hairline, content. No container.
struct PageSection<Content: View, Accessory: View>: View {
    let title: String
    let accessory: Accessory
    let content: Content

    init(title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .center) {
                Text(title).font(TypeScale.heading).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
                Spacer()
                accessory
            }
            Hairline()
            content
        }
    }
}

extension PageSection where Accessory == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, accessory: { EmptyView() }, content: content)
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.primary(0.09)).frame(height: 1) }
}

struct PageHeader: View {
    let title: String
    let summary: String
    var symbol: String? = nil
    var tint: Color = Theme.plateau
    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            if let symbol { IconTile(symbol: symbol, tint: tint, size: 36).padding(.top, 1) }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(TypeScale.title).accessibilityAddTraits(.isHeader)
                Text(summary).font(TypeScale.body).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Chips and notices

/// Status label: a small solid pill with a faint edge, never a dashed one, so it can't be taken for a
/// control that can't be used (that is the one with a dashed outline). It leads with a status mark: the
/// state's symbol, else a dot. `dashed` = intent that isn't happening, or possible but switched off: the mark is
/// then a dashed circle, the same sign the notices use for what can't happen now.
struct Chip: View {
    let text: String
    let color: Color
    var symbol: String?
    var dashed = false
    /// Something happening right now (charging, discharging, calibrating, too warm): a solid fill with
    /// white text. Resting states and plain facts keep the tint.
    var filled = false
    /// The chip opens an explanation (a feature badge): a trailing chevron says so.
    var links = false

    var body: some View {
        HStack(spacing: 3) {
            mark.accessibilityHidden(true)
            Text(text).font(TypeScale.label)
            if links {
                Image(systemName: "chevron.forward").font(.system(size: 8, weight: .bold)).accessibilityHidden(true)
            }
        }
        .padding(.leading, 6).padding(.trailing, links ? 6 : 7).padding(.vertical, 2)
        .foregroundStyle(filled && !dashed ? AnyShapeStyle(Color.white) : AnyShapeStyle(Theme.ink(color)))
        .background {
            if filled && !dashed {
                Capsule().fill(Theme.strong(color))
            } else {
                // Palette.tint: the tint over a surface, so the ink reads on the window and the popover
                // too (BadgeContrastTests; dusk and ember ink fail on the tint alone in dark mode).
                ZStack { Capsule().fill(Theme.surfaceFill); Capsule().fill(color.opacity(0.14)) }
            }
        }
        // A faint solid edge, so the pill holds its shape on the hero's wash of the same colour (never
        // dashed: that's a control that can't act); at full strength with Increase Contrast.
        .overlay(Capsule().strokeBorder(Theme.line(color, filled && !dashed ? 0 : 0.35), lineWidth: 1))
        .fixedSize()
    }

    @ViewBuilder private var mark: some View {
        if let symbol = symbol ?? (dashed ? "circle.dashed" : nil) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
        } else {
            Circle().fill(filled ? AnyShapeStyle(Color.white) : AnyShapeStyle(Theme.ink(color))).frame(width: 5, height: 5)
        }
    }
}

/// Explains something Plateau can't do right now. Dashed, like everything that isn't happening. An
/// `action` is the way on (install the helper, open Battery Settings): a solid button, since it can act.
struct NoticeBox: View {
    let lines: [String]
    var action: (title: String, run: () -> Void)? = nil
    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Image(systemName: "circle.dashed").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.slate)
                            .accessibilityHidden(true)
                        Text(line).font(TypeScale.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let action {
                    Button(action.title, action: action.run)
                        .plateauButton(.secondary)
                        .padding(.leading, 19)   // under the text, past the mark
                        .padding(.top, Space.xs)
                }
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.surfaceFill))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius)
                .strokeBorder(Theme.line(Theme.slate, 0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
    }
}

/// The result of the last action that didn't go as asked. One line, in the neutral notice style, with
/// a button to dismiss it; the model clears it after five minutes on its own.
struct ActionMessageBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let message = model.lastActionMessage {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Image(systemName: "info.circle").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.slate)
                    .accessibilityHidden(true)
                Text(message).font(TypeScale.caption).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { model.dismissActionMessage() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss message")
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.surfaceFill))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.line(Theme.slate, 0.7), lineWidth: 1))
            .accessibilityElement(children: .contain)
        }
    }
}

/// Real conditions that need attention. Solid, in the colour of the state they describe (a weak
/// charger means the battery is spending stored energy: ochre), unlike the dashed `NoticeBox`.
struct WarningBox: View {
    /// The battery can't be read, and what to do about it: one message, one warning sign.
    @MainActor static var batteryUnreadable: WarningBox {
        WarningBox(lines: [AppModel.batteryUnreadableNotice + " " + AppModel.batteryUnreadableAdvice],
                   color: Theme.slate, symbol: "exclamationmark.triangle")
    }

    let lines: [String]
    var color: Color = Theme.ochre
    var symbol = "powerplug"
    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink(color))
                            .accessibilityHidden(true)
                        Text(line).font(TypeScale.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Warning: \(line)")
                }
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.controlRadius).fill(color.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.line(color, 0.75), lineWidth: 1))
        }
    }
}

/// States plainly how much control Plateau has: simulation, preview, or monitoring only.
struct ModeBanner: View {
    let symbol: String
    let title: String
    let color: Color
    let message: String
    /// A link under the message, such as "See why in Hardware & Safety".
    var link: (title: String, action: () -> Void)? = nil
    /// Plain words in the link's place, where the link would lead to the page already shown: the banner
    /// keeps one height on every page, so pages don't jump under it.
    var note: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink(color))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(TypeScale.heading).foregroundStyle(Theme.ink(color))
                Text(message).font(TypeScale.caption).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                if let link {
                    Button(link.title, action: link.action)
                        .buttonStyle(.link)
                        .font(TypeScale.caption)
                        .underline()   // reads as a link, like the footer's
                        .foregroundStyle(Theme.ink(color))
                        .padding(.top, 2)
                } else if let note {
                    Text(note).font(TypeScale.caption).foregroundStyle(Theme.ink(color)).padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZStack {
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.surfaceFill)
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(color.opacity(0.10))
        })
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius)
            .strokeBorder(Theme.line(color, 0.75), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])))
        // With a link the button must stay its own element, or VoiceOver can't press it.
        .accessibilityElement(children: link == nil ? .combine : .contain)
    }
}

/// True while the pure simulator drives the UI: feature badges then read "Simulated", never "Works".
private struct SimulatedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var plateauSimulated: Bool {
        get { self[SimulatedKey.self] }
        set { self[SimulatedKey.self] = newValue }
    }
}

/// Renderer only: a fixed height cap for the popover, so screenshots don't depend on the screen.
private struct PopoverHeightCapKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
extension EnvironmentValues {
    var plateauPopoverHeightCap: CGFloat? {
        get { self[PopoverHeightCapKey.self] }
        set { self[PopoverHeightCapKey.self] = newValue }
    }
}

/// Renderer only: draw a `previewProbe` preview the way normal mode would show it (mode banner, footer,
/// helper status), to document the state this Mac really runs in. Never set by the app itself.
private struct RenderAsNormalModeKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var plateauRenderAsNormalMode: Bool {
        get { self[RenderAsNormalModeKey.self] }
        set { self[RenderAsNormalModeKey.self] = newValue }
    }
}

struct FeatureBadge: View {
    let status: FeatureStatus?
    @Environment(\.plateauSimulated) private var simulated
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        if simulated, let s = status, s.state == .works || s.state == .approximate {
            Chip(text: "Simulated", color: Theme.dusk, symbol: "flask", dashed: true)
                .help("Works against the simulated battery only. Says nothing about this Mac.")
        } else if let s = status, s.state != .works {
            // A badge says what's missing in a word; the reason is a click away on Hardware & Safety. One
            // that needs the helper leads to the Helper section, where it's installed or started.
            let toHelper = s.state == .needsHelper
            Button {
                if toHelper { showHelperSection(openWindow) } else { openDashboard(openWindow, page: .hardware, feature: s.name) }
            } label: {
                // The pill is about 18 pt tall; the click area reaches 4 pt above and below it without
                // moving anything around it (small hit targets).
                Chip(text: s.title, color: Theme.color(s.state), symbol: Theme.symbol(s.state), dashed: Theme.isDashed(s.state), links: true)
                    .padding(.vertical, 4).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -4)
            .help("\(s.detail) Click for \(toHelper ? "the helper in " : "")Hardware & Safety.")
            .accessibilityLabel(s.title)
            .accessibilityHint("\(s.detail) Opens \(toHelper ? "the helper in " : "")Hardware & Safety.")
        }
    }
}

/// Opens Hardware & Safety at its Helper section, where the helper is installed, started or updated
/// (and setting up on this Mac follows). The same route as the first-launch offer's Install.
@MainActor
func showHelperSection(_ openWindow: OpenWindowAction) {
    DashboardNavigation.shared.focusHelper = true
    openDashboard(openWindow, page: .hardware)
}

// MARK: - Buttons

/// Renderer only: draws every usable button and tile as if the pointer were on it. Never set by the app itself.
private struct RenderHoveredKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var plateauRenderHovered: Bool {
        get { self[RenderHoveredKey.self] }
        set { self[RenderHoveredKey.self] = newValue }
    }
}

private extension View {
    /// Follows the pointer for a hover highlight. A click can close the menu-bar window under the pointer
    /// without the pointer ever leaving the button, so a window losing the keyboard ends the hover too.
    func tracksHover(_ hovering: Binding<Bool>) -> some View {
        onHover { hovering.wrappedValue = $0 }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                if hovering.wrappedValue { hovering.wrappedValue = false }
            }
    }
}

/// The one button style. Primary = filled; secondary = tinted; quiet = neutral.
struct PlateauButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet }
    var kind: Kind = .secondary
    var tint: Color = Theme.plateau

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, kind: kind, tint: tint)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let kind: Kind
        let tint: Color
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.plateauRenderHovered) private var renderHovered
        // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
        private let _hovering = State<Bool>(initialValue: false)
        private var hovered: Bool { isEnabled && (_hovering.wrappedValue || renderHovered) }

        var body: some View {
            configuration.label
                .font(TypeScale.button)
                .padding(.horizontal, Space.m).padding(.vertical, 6)
                .foregroundStyle(!isEnabled ? AnyShapeStyle(Theme.muted) : kind == .primary ? AnyShapeStyle(Color.white) : (kind == .quiet ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.ink(tint))))
                .background(DisabledAwareBackground(enabled: isEnabled, fill: background, outline: outline))
                .opacity(configuration.isPressed ? 0.75 : 1)
                .contentShape(Rectangle())
                .tracksHover(_hovering.projectedValue)
        }

        private var background: Color {
            switch kind {
            case .primary: return hovered ? Theme.strongHover(tint) : Theme.strong(tint)
            case .secondary: return tint.opacity(hovered ? Palette.hoverTint : 0.14)
            case .quiet: return Color.primary.opacity(hovered ? 0.13 : 0.06)
            }
        }

        /// Drawn only with Increase Contrast: the pale fill alone doesn't show where the button ends.
        private var outline: Color {
            switch kind {
            case .primary: return .clear
            case .secondary: return Theme.line(tint, 0)
            case .quiet: return Theme.primary(0)
            }
        }
    }
}

extension View {
    func plateauButton(_ kind: PlateauButtonStyle.Kind = .secondary, tint: Color = Theme.plateau) -> some View {
        buttonStyle(PlateauButtonStyle(kind: kind, tint: tint))
    }
}

/// Enabled controls are filled; unavailable ones follow the dashed rule (possible, but not now).
struct DisabledAwareBackground: View {
    let enabled: Bool
    let fill: Color
    var outline: Color = .clear
    var body: some View {
        if enabled {
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(fill)
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(outline, lineWidth: 1))
        } else {
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.surfaceFill)
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius)
                    .strokeBorder(Theme.line(Theme.slate, 0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
    }
}

/// The plain style fades a disabled button's whole label, background included; tiles draw their own
/// disabled look (dashed outline, readable text), so this style only reacts to pressing.
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Icon-over-label action; same colour rules as the secondary button. An unavailable tile is dashed and
/// says why in a short caption (the feature badge's words), with the full reason on hover and to VoiceOver.
struct ActionTile: View {
    let title: String
    let symbol: String
    let tint: Color
    /// A few words under the title while the tile can be used ("To 80%").
    var caption: String? = nil
    var disabled = false
    /// Shown as a tooltip and to VoiceOver when the tile can't be used.
    var disabledReason: String? = nil
    /// A few words under the title when the tile can't be used ("Off until checked", "Plug in first").
    var disabledCaption: String? = nil
    /// While disabled, a click still runs `action`, which opens the page that says why; the tile keeps
    /// its disabled look. For reasons of the moment ("Plug in first") leave it false.
    var explains = false
    let action: () -> Void

    @Environment(\.plateauRenderHovered) private var renderHovered
    // Stored directly, as in `PlateauButtonStyle`.
    private let _hovering = State<Bool>(initialValue: false)
    /// Only a tile that can be used lights up; an unavailable one keeps its dashed look.
    private var hovered: Bool { !disabled && (_hovering.wrappedValue || renderHovered) }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Group {
                    if disabled {
                        Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.6))
                            .frame(width: 28, height: 28)
                    } else {
                        Circle().fill(LinearGradient(colors: [tint, Theme.strong(tint)], startPoint: .top, endPoint: .bottom))
                            .frame(width: 32, height: 32)
                            .shadow(color: Theme.strong(tint).opacity(0.35), radius: 3, y: 1.5)
                            .overlay(Image(systemName: symbol).font(.system(size: 14, weight: .bold)).foregroundStyle(.white))
                    }
                }
                .padding(.bottom, 2)
                Text(title).font(TypeScale.label).lineLimit(1)
                    .foregroundStyle(disabled ? AnyShapeStyle(Color.primary.opacity(0.72)) : AnyShapeStyle(Theme.ink(tint)))
                if let shown = disabled ? disabledCaption : caption {
                    // A tile that opens its explanation says so with a chevron, tied to the last
                    // word by a no-break space so it never wraps onto a line of its own.
                    (disabled && explains ? Text("\(Text(shown))\u{00A0}\(Image(systemName: "chevron.forward"))") : Text(shown))
                        .font(TypeScale.footnote).foregroundStyle(Theme.muted)
                        .lineLimit(2).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, Space.s).padding(.horizontal, Space.xs)
            // Top-aligned: tiles in a row line up by icon and title whether or not they have a caption.
            .frame(maxWidth: .infinity, minHeight: 50, maxHeight: .infinity, alignment: .top)
            .background {
                if disabled {
                    DisabledAwareBackground(enabled: false, fill: .clear)
                } else {
                    RoundedRectangle(cornerRadius: Theme.controlRadius)
                        .fill(LinearGradient(colors: [tint.opacity(hovered ? Palette.hoverTint : 0.12), tint.opacity(Palette.hoverTint)], startPoint: .top, endPoint: .bottom))
                        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.line(tint, hovered ? 1 : 0.7), lineWidth: 1.5))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TileButtonStyle())
        .tracksHover(_hovering.projectedValue)
        .disabled(disabled && !explains)
        .help(disabled ? (disabledReason ?? "Not available right now") + (explains ? ". Click for Hardware & Safety." : "") : title)
        .accessibilityLabel(disabled && explains ? "\(title), unavailable" : (caption.map { disabled ? title : "\(title), \($0.lowercased())" } ?? title))
        .accessibilityHint(disabled ? (disabledReason ?? "Not available right now") + (explains ? ". Opens Hardware & Safety to show why." : "") : "")
        // The short reason as the value too, so it's heard with hints off.
        .accessibilityValue(disabled ? (disabledCaption ?? "") : "")
    }
}

// MARK: - Values

struct StatValue: View {
    let title: String
    let value: String
    var detail: String?
    let symbol: String
    /// What the title means, behind an info button beside it.
    var info: String? = nil
    /// What the detail line means, behind an info button beside it.
    var detailInfo: String? = nil

    var body: some View {
        // With a button on the detail line it's one group, or VoiceOver reads that button after the
        // next statistic in the row.
        if detailInfo != nil { content.accessibilityElement(children: .contain) } else { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Space.xs) {
                // Icons in a fixed-width column, so titles start in line whatever the symbol's width.
                HStack(spacing: Space.xs) {
                    Image(systemName: symbol).frame(width: 16, alignment: .center)
                    Text(title)
                }
                .font(TypeScale.caption)
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
                if let info { InfoButton(text: info, about: title) }
            }
            Text(value).font(TypeScale.value)
                .accessibilityLabel(Spoken.stat(title: title, value: value, detail: detail))
            HStack(spacing: Space.xs) {
                Text(detail ?? " ").font(TypeScale.footnote).foregroundStyle(Theme.muted)   // placeholder keeps rows aligned
                    .accessibilityHidden(true)
                if let detail, let detailInfo { InfoButton(text: detailInfo, about: Spoken.words(detail)) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A small info button that shows a short explanation when clicked (a hover tooltip is easy to miss
/// in the menu-bar popover).
struct InfoButton: View {
    let text: String
    /// What it explains, for VoiceOver: "About Maximum capacity".
    let about: String

    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _shown = State<Bool>(initialValue: false)

    var body: some View {
        Button { _shown.wrappedValue.toggle() } label: {
            // The glyph is about 13 pt; the click area reaches 4 pt past it on every side without
            // moving anything around it (small hit targets).
            Image(systemName: "info.circle").font(TypeScale.footnote)
                .padding(4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-4)
        .foregroundStyle(Theme.muted)
        .accessibilityLabel("About \(about)")
        .popover(isPresented: _shown.projectedValue, arrowEdge: .bottom) {
            Text(text)
                .font(TypeScale.caption)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 260, alignment: .leading)
                .padding(Space.m)
        }
    }
}

// MARK: - Power flow

struct PowerFlowView: View {
    let snapshot: BatterySnapshot
    let adapterEnabled: Bool
    /// Plateau has the charger switched off: show it as switched off, not unplugged (macOS may say unplugged).
    var chargerHeldOff = false
    /// Asked back on and not yet confirmed: shown as asked, not as switched off.
    var returnAsked = false
    var compact = false

    private var batteryW: Double { snapshot.batteryPowerW }
    private var adapterW: Double? {
        guard snapshot.isPluggedIn, adapterEnabled else { return snapshot.isPluggedIn ? 0 : nil }
        return snapshot.adapterInputW ?? snapshot.systemPowerW.map { $0 + max(0, batteryW) }
    }
    private var macW: Double? { snapshot.systemPowerW ?? adapterW.map { $0 - batteryW } }

    var body: some View {
        HStack(spacing: 0) {
            node("powerplug.fill", "Charger", chargerHeldOff ? (returnAsked ? (compact ? "Switching on" : "Asked back on") : (compact ? "Off" : "Switched off")) : (snapshot.isPluggedIn ? formatWatts(adapterW) : "Unplugged"),
                 active: snapshot.isPluggedIn && adapterEnabled)
            // Neutral: power from the charger is just power. The battery leg's colour says charging or draining.
            flow(active: snapshot.isPluggedIn && adapterEnabled && (adapterW ?? 0) > 0.5, forward: true, color: Theme.slate)
            node("laptopcomputer", "Mac", formatWatts(macW), active: true)
            flow(active: abs(batteryW) > 0.5, forward: batteryW > 0, color: batteryW > 0 ? Theme.meadow : Theme.ochre)
            node("battery.75percent", "Battery", batteryW > 0.5 ? "+" + formatWatts(batteryW) : (batteryW < -0.5 ? formatWatts(batteryW) : "Resting"), active: abs(batteryW) > 0.5,
                 tint: batteryW > 0.5 ? Theme.meadow : (batteryW < -0.5 ? Theme.ochre : nil))
        }
        .frame(maxWidth: .infinity)
        // One group, so the note below is heard once and not on every node.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Power flow")
        // macOS refreshes the battery's current about once a minute; the Mac's and the charger's are live.
        .help("The battery's reading can be up to a minute old, and the others are live, so these don't always add up.")
    }

    private func node(_ symbol: String, _ title: String, _ value: String, active: Bool, tint: Color? = nil) -> some View {
        nodeBody(symbol, title, value, active: active, tint: tint)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Spoken.powerNode(title, display: value, batteryWatts: title == "Battery" ? batteryW : nil))
    }

    /// `tint`: the battery's node takes the colour of what it's doing (charging, draining), like its leg.
    private func nodeBody(_ symbol: String, _ title: String, _ value: String, active: Bool, tint: Color? = nil) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: compact ? 15 : 20, weight: tint == nil ? .regular : .semibold))
                .frame(width: compact ? 34 : 44, height: compact ? 34 : 44)
                .background(Circle().fill(tint.map { AnyShapeStyle($0.opacity(0.2)) } ?? AnyShapeStyle(Color.primary.opacity(active ? 0.09 : 0.04))))
                .overlay(Circle().strokeBorder(tint.map { Theme.line($0, 0.6) } ?? .clear, lineWidth: 1.5))
                .foregroundStyle(tint.map { AnyShapeStyle(Theme.ink($0)) } ?? (active ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Theme.muted)))
            Text(title).font(TypeScale.footnote).foregroundStyle(Theme.muted)
            // One line, never split mid-word ("Unplugg / ed"): the flow lines beside it give up the room.
            Text(value).font(TypeScale.smallValue).lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
        .frame(minWidth: compact ? 58 : 80)
        .fixedSize(horizontal: true, vertical: false)       // as wide as its words, so they don't spill out
    }

    /// Solid line with an arrow = power flowing. Dashed = no flow on this leg.
    private func flow(active: Bool, forward: Bool, color: Color) -> some View {
        ZStack {
            // A single line, so the dashes of "no flow" read as one dashed leg (a stroked rectangle drew two).
            FlowLine()
                .stroke(active ? Theme.line(color, 0.65) : Theme.line(Theme.slate, 0.7),
                        style: StrokeStyle(lineWidth: active ? 2.5 : 1.2, lineCap: .round, dash: active ? [] : [4, 3]))
                .frame(height: active ? 2.5 : 1.2)
            if active {
                Image(systemName: forward ? "chevron.right" : "chevron.left")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(color)
                    .padding(3)
                    .background(Circle().fill(.background))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, compact ? 30 : 34)
        .accessibilityHidden(true)   // the nodes say which way power goes
    }
}

/// A horizontal line through the middle of its frame.
struct FlowLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

// MARK: - Settings row

/// Title, plain explanation, status badge, control. Disables the control when the feature can't act.
struct SettingRow<Control: View>: View {
    let title: String
    let detail: String
    var feature: FeatureStatus?
    var disableWhenUnavailable = true
    @ViewBuilder var control: Control

    private var unavailable: Bool {
        guard disableWhenUnavailable, let s = feature?.state else { return false }
        return s != .works && s != .approximate
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Space.s) {
                    // The title and the explanation are heard as one; the badge stays its own element
                    // after them, so VoiceOver can still press it.
                    Text(title).font(TypeScale.heading)
                        .accessibilityLabel(detail.isEmpty ? title : "\(title). \(detail)")
                    FeatureBadge(status: feature)
                }
                if !detail.isEmpty {
                    Text(detail).font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .contain)
            Spacer(minLength: Space.m)
            control.disabled(unavailable)
        }
        .padding(.vertical, Space.s)
    }
}

/// A short set of exclusive choices, drawn with the shared button style so it aligns flush left.
struct Segmented<Value: Hashable>: View {
    let options: [(String, Value)]
    @Binding var selection: Value
    /// Names the group for VoiceOver ("Time range"). In a SettingRow the row's title already does.
    var label: String? = nil
    var body: some View {
        let group = HStack(spacing: Space.xs) {
            ForEach(options.indices, id: \.self) { i in
                let (title, value) = options[i]
                Button(title) { selection = value }
                    .plateauButton(selection == value ? .primary : .quiet)
                    .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        if let label {
            group.accessibilityElement(children: .contain).accessibilityLabel(label)
        } else {
            group
        }
    }
}

// MARK: - Keep awake

/// The keep-awake menu, shared by the popover and Settings. Its label is the current state.
struct KeepAwakeMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let control = model.sleepControl
        Menu {
            ForEach(SleepControl.Duration.allCases) { d in
                Button(d.title) { model.sleepControl.start(d, now: Date()) }
            }
            if control.isOn {
                Divider()
                Button("Turn off") { model.sleepControl.stop() }
            }
        } label: {
            // Reads the latest reading's time, so the countdown refreshes with every battery reading.
            Text(control.status(now: model.snapshot?.timestamp ?? Date())).font(TypeScale.button)
        }
        .menuStyle(.borderlessButton)
        // The ink version of plateau: the raw tint is under 4.5:1 for 12 pt text on the window grey.
        .tint(Theme.ink(Theme.plateau))
        .fixedSize()
        .help(model.sleepControlIsReal ? "Stops the Mac sleeping when idle" : "In the simulation nothing is held")
        // The name goes on a group around the menu: on a Menu itself macOS drops the label and the value,
        // and VoiceOver hears only "Off, menu button".
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keep awake")
    }
}

// MARK: - Work only while seen

/// Whether any of the window can be seen: false while it's closed, minimised, wholly covered or on another
/// Space, and while the display sleeps.
private struct OnScreenKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var plateauOnScreen: Bool {
        get { self[OnScreenKey.self] }
        set { self[OnScreenKey.self] = newValue }
    }
}

extension View {
    /// Tells the views inside whether their window can be seen (`plateauOnScreen`). Put it on a window's root.
    func reportsOnScreen() -> some View { modifier(ReportsOnScreen()) }
}

private struct ReportsOnScreen: ViewModifier {
    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _onScreen = State<Bool>(initialValue: true)

    func body(content: Content) -> some View {
        content.environment(\.plateauOnScreen, _onScreen.wrappedValue)
            .background(OcclusionReader { if $0 != _onScreen.wrappedValue { _onScreen.wrappedValue = $0 } })
    }
}

/// An invisible view that follows its window's occlusion state: SwiftUI has no word for it.
private struct OcclusionReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Reader { Reader(onChange) }
    func updateNSView(_ view: Reader, context: Context) { view.onChange = onChange }

    final class Reader: NSView {
        var onChange: (Bool) -> Void
        init(_ onChange: @escaping (Bool) -> Void) { self.onChange = onChange; super.init(frame: .zero) }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewWillMove(toWindow new: NSWindow?) {
            let name = NSWindow.didChangeOcclusionStateNotification
            if let window { NotificationCenter.default.removeObserver(self, name: name, object: window) }
            if let new { NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: new) }
        }
        /// Once SwiftUI is done updating: it's making this view now.
        override func viewDidMoveToWindow() { DispatchQueue.main.async { [weak self] in self?.changed() } }
        @objc private func changed() { onChange(window?.occlusionState.contains(.visible) ?? false) }
    }
}

/// A page's content, only while its window is open. SwiftUI keeps a closed window's views and goes on
/// redrawing them at every reading, so a costly page is let go when it closes and made again when it opens.
/// What the user typed or chose must be kept outside.
struct WhileOpen<Content: View>: View {
    @ViewBuilder var content: Content
    // SwiftUI's @State macro plugin ships only with Xcode; State is stored directly instead.
    private let _open = State<Bool>(initialValue: true)

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if _open.wrappedValue { content }
        }
        .onAppear { _open.wrappedValue = true }
        .onDisappear { _open.wrappedValue = false }
    }
}
