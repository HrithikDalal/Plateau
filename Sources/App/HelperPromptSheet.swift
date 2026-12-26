import AppKit
import SwiftUI

/// The first-launch offer to install the helper, shown once over the dashboard (see
/// AppModel+HelperPrompt.swift). "Install helper" hands over to the Helper section's own Install, so
/// the password note, progress and result show where they always do.
struct HelperPromptSheet: View {
    let install: () -> Void
    let skip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.m) {
                IconTile(symbol: DashboardPage.hardware.symbol, tint: DashboardPage.hardware.tint, size: 30)
                Text(HelperPrompt.title).font(TypeScale.title).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(HelperPrompt.what).font(TypeScale.body)
                .fixedSize(horizontal: false, vertical: true)
            Text(HelperPrompt.afterwards).font(TypeScale.body)
                .fixedSize(horizontal: false, vertical: true)
            Text(HelperPrompt.later).font(TypeScale.caption).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s) {
                Spacer(minLength: 0)
                Button(HelperPrompt.skip, action: skip).plateauButton(.secondary)
                    .keyboardShortcut(.cancelAction)
                Button(HelperPrompt.install, action: install).plateauButton(.primary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, Space.xs)
        }
        .padding(Space.xl)
        .frame(width: 480)
        .background(LetsPlateauQuit())
    }
}

/// While a sheet is up macOS refuses to quit the app, without a word, and Plateau would hold up a restart.
private struct LetsPlateauQuit: NSViewRepresentable {
    final class Finder: NSView {
        override func viewDidMoveToWindow() { window?.preventsApplicationTerminationWhenModal = false }
    }
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {}
}
