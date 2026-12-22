import SwiftUI

/// Hardware & Safety → "Setting up on this Mac": each feature the helper checks, its state, and what
/// the person can do about it.
struct SetupSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.plateauRenderAsNormalMode) private var asNormal

    var body: some View {
        PageSection(title: "Setting up on this Mac") {
            if let setup = model.setup {
                Text("Plateau checks each feature on this Mac when it can and switches on the ones that pass. A check undoes what it changed when it ends, and you can stop it while it runs.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(SetupFeature.allCases, id: \.self) { f in
                    row(f, setup: setup)
                    Hairline()
                }
            } else {
                Text(model.helper == .connected
                     ? "This helper doesn't check features by itself yet. Update the helper above."
                     : "Once the helper is installed, Plateau checks each feature on this Mac and switches on the ones that pass.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func row(_ f: SetupFeature, setup: SetupStatus) -> some View {
        let s = setup.state(f) ?? SetupFeatureState(feature: f, consented: false)
        let now = model.currentDate()
        let waiting = SetupScheduler.waiting(for: f, battery: model.snapshot, macOSLimit: model.systemLimit)
        let words = SetupRow.words(s, running: setup.running, waiting: waiting, now: now,
                                   awaitingAnswer: f == .magsafeLED && model.awaitingLEDAnswer(now: now),
                                   on: model.policy.allows(f))
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SetupRow.title(f)).font(TypeScale.heading)
                Text(words).font(TypeScale.caption).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.m)
            actions(f, s, setup: setup, now: now)
        }
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func actions(_ f: SetupFeature, _ s: SetupFeatureState, setup: SetupStatus, now: Date) -> some View {
        let r = s.record
        if setup.running?.feature == f {
            Button("Stop") { model.stopCheck() }.plateauButton(.secondary)
        } else if setup.running == nil, s.consented {
            if f == .magsafeLED, model.awaitingLEDAnswer(now: now) {
                Button("Answer") { model.ledSheetShowing = true }.plateauButton(.primary)
            } else if r?.switchedOffByYou == true
                        || (r?.stillCounts(stamp: AppModel.machineStamp) == true && !model.policy.allows(f)) {
                Button("Check and switch on") { check(f) }.plateauButton(.secondary)
            } else if r?.stillCounts(stamp: AppModel.machineStamp) == true, model.policy.allows(f) {
                Button("Switch off") { model.switchOff(f) }.plateauButton(.quiet)
            } else if r?.result == .failed || (r?.result == .stopped && r?.detail == CheckRecord.stoppedByYou) {
                Button("Check again") { check(f) }.plateauButton(.secondary)
            } else if f == .magsafeLED, r?.result != .restoring {
                Button("Check the light") { check(f) }.plateauButton(.secondary)
            }
        }
    }

    /// The MagSafe light needs the person watching: its check starts from the sheet.
    private func check(_ f: SetupFeature) {
        if f == .magsafeLED { model.ledSheetShowing = true } else { model.requestCheck(f) }
    }
}

/// The MagSafe light check: "Watch the MagSafe light", the sequence, then "Did it go green, orange, then off?".
struct LEDCheckSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let now = model.currentDate()
        VStack(alignment: .leading, spacing: Space.l) {
            Text("Watch the MagSafe light").font(TypeScale.title)
            switch model.ledSheetStep(now: now) {
            case .question:
                Text("Did it go green, orange, then off?").font(TypeScale.body)
                Text("Plateau switches the light on only if you saw all three.")
                    .font(TypeScale.caption).foregroundStyle(Theme.muted)
                HStack(spacing: Space.s) {
                    Spacer(minLength: 0)
                    Button("No") { model.answerLED(looked: false); model.ledSheetShowing = false }.plateauButton(.secondary)
                    Button("Yes") { model.answerLED(looked: true); model.ledSheetShowing = false }.plateauButton(.primary)
                        .keyboardShortcut(.defaultAction)
                }
            case .watching:
                HStack(spacing: Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Look at the light on the MagSafe connector now.").font(TypeScale.body)
                }
            case .finished(let words), .refused(let words):
                Text(words).font(TypeScale.body).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s) {
                    Spacer(minLength: 0)
                    Button("Close") { model.ledSheetShowing = false }.plateauButton(.primary)
                        .keyboardShortcut(.defaultAction)
                }
            case .intro:
                Text("Plateau turns the light on the MagSafe connector green, then orange, then off, and puts it back as it was. It takes a few seconds; keep your eyes on it.")
                    .font(TypeScale.body).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s) {
                    Spacer(minLength: 0)
                    Button("Cancel") { model.ledSheetShowing = false }.plateauButton(.secondary)
                        .keyboardShortcut(.cancelAction)
                    Button("Start") { model.startLEDCheck() }.plateauButton(.primary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.setupCheckRunning != nil || model.ledStartedAt != nil)
                }
            }
        }
        .padding(Space.xl)
        .frame(width: 420)
    }
}

/// The popover's line while a check runs, in the mode banner's place.
struct SetupBannerView: View {
    @Environment(AppModel.self) private var model
    let feature: SetupFeature

    var body: some View {
        HStack(spacing: Space.s) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(SetupBanner.text(feature)).font(TypeScale.heading).foregroundStyle(Theme.ink(Theme.sky))
                .fixedSize(horizontal: false, vertical: true)   // wraps rather than cut "on this Mac" off
            Spacer(minLength: Space.s)
            Button("Stop") { model.stopCheck() }.plateauButton(.secondary, tint: Theme.sky)
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZStack {
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.surfaceFill)
            RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.sky.opacity(0.10))
        })
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.line(Theme.sky, 0.75), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
