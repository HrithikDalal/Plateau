import AppKit
import SwiftUI

/// The apps and processes using the most energy now, longest bar first. Bars are relative to the
/// busiest row: the score has no fixed scale (it's Activity Monitor's energy impact, not watts).
struct EnergyUsersView: View {
    let monitor: EnergyMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if monitor.users.isEmpty {
                Text(monitor.problem ?? (monitor.lastRead == nil ? "Reading energy use…" : "Nothing is using significant energy right now."))
                    .font(TypeScale.body).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } else {
                let top = max(monitor.users.map(\.impact).max() ?? 1, 1)
                ForEach(monitor.users) { user in
                    EnergyRow(user: user, share: user.impact / top)
                }
                if let problem = monitor.problem {
                    Text(problem + " The list is from the last good reading.").font(TypeScale.footnote).foregroundStyle(Theme.muted)
                }
            }
            Text("Energy impact, as in Activity Monitor: a relative score, not watts. Updated every 30 seconds while this page is open.")
                .font(TypeScale.footnote).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct EnergyRow: View {
    let user: EnergyUser
    let share: Double

    var body: some View {
        HStack(spacing: Space.m) {
            icon.frame(width: 20, height: 20)
            Text(user.name).font(TypeScale.body).lineLimit(1)
                .foregroundStyle(user.isApp ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Theme.muted))
                .frame(width: 180, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.primary(0.08, increasedAlpha: 0.2))
                    Capsule().fill(ChartStyle.neutral).frame(width: max(6, geo.size.width * share))
                }
            }
            .frame(height: 8)
            Text(String(format: "%.1f", user.impact)).font(TypeScale.smallValue).monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(user.name), energy impact \(String(format: "%.1f", user.impact))\(user.isApp ? "" : ", background process")")
    }

    @ViewBuilder private var icon: some View {
        if user.isApp, let image = NSRunningApplication(processIdentifier: user.pid)?.icon {
            Image(nsImage: image).resizable().interpolation(.high)
        } else {
            // An app whose icon can't be had: a window, not an empty square that reads as a checkbox (UX audit #17).
            Image(systemName: user.isApp ? "macwindow" : "gearshape.2").foregroundStyle(Theme.muted)
        }
    }
}

/// CPU, GPU and Neural Engine power from the helper's powermetrics sample: one row each, a bar against
/// the largest, the value in watts. A part powermetrics didn't report is left out, not shown as zero.
struct PowerBreakdownView: View {
    let sample: PowerSample

    private var rows: [(name: String, symbol: String, mW: Double)] {
        [("CPU", "cpu", sample.cpuMilliwatts), ("GPU", "square.grid.3x3.fill", sample.gpuMilliwatts),
         ("Neural Engine", "brain", sample.aneMilliwatts)]
            .compactMap { r in r.2.map { (r.0, r.1, $0) } }
    }

    var body: some View {
        let peak = max(1, rows.map(\.mW).max() ?? 1)
        VStack(alignment: .leading, spacing: Space.s) {
            ForEach(rows, id: \.name) { r in
                HStack(spacing: Space.m) {
                    Image(systemName: r.symbol).frame(width: 18).foregroundStyle(Theme.muted).accessibilityHidden(true)
                    Text(r.name).font(TypeScale.body).frame(width: 120, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.primary(0.08, increasedAlpha: 0.2))
                            Capsule().fill(ChartStyle.neutral).frame(width: max(4, g.size.width * r.mW / peak))
                        }
                    }
                    .frame(height: 6)
                    Text(PowerBreakdownFormat.watts(r.mW)).font(TypeScale.smallValue).monospacedDigit().frame(width: 64, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(r.name), \(PowerBreakdownFormat.watts(r.mW))")
            }
        }
    }

}
