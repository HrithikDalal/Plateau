import AppKit
import SwiftUI

/// Renders every screen to PNG from synthetic data (launch with --render-snapshots DIR).
/// Used as a safe visual test: the model is in simulation-only mode, so no hardware is touched.
@MainActor
enum SnapshotRenderer {
    static func renderAll(model: AppModel, to dir: String) {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        var settings = ChargeSettings()
        settings.chargeLimit = 80
        settings.heatProtectionEnabled = true
        model.settings = settings
        model.seedSyntheticHistory(hours: 30)
        model.energy.refresh(now: Date(), force: true)   // the simulator's pretend list
        let start = Calendar.current.date(bySettingHour: 1, minute: 0, second: 0, of: Date().addingTimeInterval(86_400))!
        model.addTask(Scheduler.monthlyCalibrationTemplate(start: start))
        model.addTask(ScheduledTask(action: .topUp, start: start, rule: .weekly([2, 4, 6])))
        model.taskLog = [ScheduleLogEntry(taskID: UUID(), action: .setChargeLimit(80), occurrence: Date().addingTimeInterval(-86_400),
                                          ranAt: Date().addingTimeInterval(-86_390), outcome: "Done")]

        // Popover in several states.
        model.sim = SimulatedBattery(charge: 80.4, pluggedIn: true, temperatureC: 31)
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-holding", to: url)
        render(PopoverView(), model: model, width: 348, name: "popover-holding-dark", to: url, dark: true)
        render(PopoverView(), model: model, width: 348, name: "popover-hovered", to: url, hovered: true)
        render(PopoverView(), model: model, width: 348, name: "popover-hovered-dark", to: url, dark: true, hovered: true)
        render(PopoverView(), model: model, width: 348, name: "popover-holding-busy", to: url, busy: true)
        render(PopoverView(), model: model, width: 348, name: "popover-holding-busy-dark", to: url, dark: true, busy: true)

        // Keep awake on (simulation-only: no power assertion is created).
        model.sleepControl.start(.hour1, now: Date().addingTimeInterval(-25 * 60))
        model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-keep-awake", to: url)
        model.lowPowerRules.enabled = true
        render(DashboardPageSnapshot(page: .settings), model: model, width: 868, name: "page-settings-keep-awake", to: url)
        model.lowPowerRules.enabled = false
        model.sleepControl.stop()

        // Popover layouts and the settings that choose them.
        model.popoverLayout.apply(.minimalist)
        render(PopoverView(), model: model, width: 348, name: "popover-layout-minimalist", to: url)
        model.popoverLayout.apply(.powerUser)
        render(PopoverView(), model: model, width: 348, name: "popover-layout-power-user", to: url)
        render(PopoverView(), model: model, width: 348, name: "popover-layout-power-user-dark", to: url, dark: true)
        model.popoverLayout.move(.history, by: -3)
        model.popoverLayout.setVisible(.keepAwake, false)
        model.menuBarStyle = .iconAndPower
        render(DashboardPageSnapshot(page: .menuBar), model: model, width: 868, name: "page-menu-bar-popover-custom", to: url)
        model.popoverLayout = PopoverLayout()
        model.menuBarStyle = .iconAndPercent

        model.sim = SimulatedBattery(charge: 52, pluggedIn: true, temperatureC: 33)
        model.controller = ChargeController()
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-charging", to: url)

        // A 5 W charger against the pretend Mac's 9 W: a minute of readings, given straight to the watch.
        model.sim = SimulatedBattery(charge: 70, pluggedIn: true, temperatureC: 31)
        model.sim.adapterW = 5
        model.controller = ChargeController()
        model.popoverLayout.move(.powerFlow, by: -2)
        var watch = WeakChargerWatch()
        for ago in stride(from: 75.0, through: 0, by: -15) {   // readings 15 s apart: one unbroken run
            watch.update(adapterWatts: 5, systemPowerW: model.sim.systemLoadW, now: Date().addingTimeInterval(-ago))
        }
        model.weakCharger = watch
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-weak-charger", to: url)
        render(PopoverView(), model: model, width: 348, name: "popover-weak-charger-dark", to: url, dark: true)
        render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-weak-charger", to: url)
        model.popoverLayout = PopoverLayout()
        model.weakCharger = WeakChargerWatch()

        // On battery, with the power flow moved up so the unplugged charger shows.
        model.sim = SimulatedBattery(charge: 75, pluggedIn: false, temperatureC: 30)
        model.controller = ChargeController()
        model.popoverLayout.move(.powerFlow, by: -2)
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-on-battery", to: url)
        render(PopoverView(), model: model, width: 348, name: "popover-on-battery-dark", to: url, dark: true)
        // The charger asked back on, not yet confirmed: neither "switched off" nor on.
        model.chargerHeldOff = true
        if model.chargerReturnAsked {
            render(PopoverView(), model: model, width: 348, name: "popover-charger-asked-on", to: url)
            render(DashboardView(), model: model, width: 1040, height: 760, name: "dashboard-window-charger-asked-on", to: url)
        }
        model.chargerHeldOff = false
        model.popoverLayout = PopoverLayout()

        // No reading at all (the battery can't be read): the popover says why instead of "Reading the battery…".
        model.snapshot = nil
        model.batteryReadFailing = true
        render(PopoverView(), model: model, width: 348, name: "popover-unreadable", to: url)
        model.batteryReadFailing = false

        model.sim = SimulatedBattery(charge: 93, pluggedIn: true, temperatureC: 31)
        model.controller = ChargeController()
        model.tick(advanceSimulation: false)
        model.startDischarge(to: 80)
        // Two ticks: the simulator, like Mac16,7, reports the switched-off charger as unplugged from the second.
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-discharging", to: url)
        render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-discharging", to: url)
        model.stopDischarge()
        model.tick(advanceSimulation: false)
        model.lastActionMessage = "Top up didn't start: plug in the charger first."
        render(PopoverView(), model: model, width: 348, name: "popover-action-message", to: url)
        render(PopoverView(), model: model, width: 348, name: "popover-action-message-dark", to: url, dark: true)
        model.lastActionMessage = nil

        // Charging paused by hand, in the menu-bar window and on Charge Control.
        model.sim = SimulatedBattery(charge: 61, pluggedIn: true, temperatureC: 30)
        model.controller = ChargeController()
        model.tick(advanceSimulation: false)
        model.startPause()
        model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-paused", to: url)
        render(PopoverView(), model: model, width: 348, name: "popover-paused-dark", to: url, dark: true)
        render(DashboardPageSnapshot(page: .control), model: model, width: 868, name: "page-charge-control-paused", to: url)
        model.stopPause()

        model.sim = SimulatedBattery(charge: 61, pluggedIn: true, temperatureC: 39.5)
        model.controller = ChargeController()
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-heat", to: url)

        model.sim = SimulatedBattery(charge: 47, pluggedIn: true, temperatureC: 30)
        model.controller = ChargeController()
        model.controller.calibration = CalibrationRun(startedAt: Date().addingTimeInterval(-9000), lowTarget: 10)
        model.controller.calibration?.phase = .dischargeToLow
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-calibrating", to: url)
        for page in DashboardPage.allCases {
            render(DashboardPageSnapshot(page: page), model: model, width: 868, name: "page-\(slug(page))", to: url)
            render(DashboardPageSnapshot(page: page), model: model, width: 868, name: "page-\(slug(page))-dark", to: url, dark: true)
        }

        // The honest matrix for the Mac Plateau was developed on, from its recorded read-only probe
        // (fixture; no hardware is read here). Default policy, helper not installed.
        model.previewProbe = HardwareProbe(smcAvailable: true, adapterControl: .chie,
                                           temperatureKeys: ["TB0T", "TB1T", "TB2T"], systemPowerKey: "PSTR", adapterPowerKey: "PDTR")
        render(DashboardPageSnapshot(page: .hardware), model: model, width: 868, name: "page-hardware-this-mac", to: url)
        // The Helper section's states, from fixtures: no helper and no password prompt are involved.
        let refused = AppModel.result(of: .remove(acceptLeftovers: false), .finished(status: 3, output: "Daemon stopped.\nRollback incomplete. Nothing was removed, so the helper and its record can still restore the charger."), stoppedNow: true)
        let chargerWarning = AppModel.result(of: .remove(acceptLeftovers: false), .finished(status: 4, output: ""), stoppedNow: true)
        let helperStates: [(String, HelperSetupState, HelperAction?, HelperActionResult?, String?)] = [
            ("not-installed", .notInstalled, nil, nil, nil),
            ("running", .running, nil, nil, nil),
            ("not-admin", .notAdmin, nil, nil, nil),
            ("blocked", .running, nil, nil, "Stop the discharge first: changing the helper stops it."),
            ("working", .notInstalled, .install, nil, nil),
            ("refused-removal", .stopped, nil, refused, nil),
            ("charger-warning", .stopped, nil, chargerWarning, nil),
        ]
        for (name, state, running, result, blocker) in helperStates {
            for dark in [false, true] {
                render(HelperSetupControls(state: state, running: running, result: result, blocker: blocker, startBlocker: nil, perform: { _ in })
                        .padding(Space.xxl).frame(maxWidth: 780, alignment: .leading).tint(Theme.plateau),
                       model: model, width: 868, name: "helper-\(name)\(dark ? "-dark" : "")", to: url, dark: dark)
            }
        }
        render(SchedulePage(initialRule: 3).padding(Space.xxl).frame(maxWidth: 780, alignment: .leading).tint(Theme.plateau),
               model: model, width: 868, name: "page-schedule-chosen-days", to: url)
        // Synthetic battery above the limit: Plateau wants to hold, but this Mac can't pause charging.
        model.controller = ChargeController()
        model.sim = SimulatedBattery(charge: 85, pluggedIn: true, temperatureC: 26)
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-this-mac", to: url)
        render(PopoverView(), model: model, width: 348, name: "popover-this-mac-dark", to: url, dark: true)
        render(PopoverView(), model: model, width: 348, name: "popover-this-mac-busy", to: url, busy: true)
        render(PopoverView(), model: model, width: 348, name: "popover-this-mac-busy-dark", to: url, dark: true, busy: true)
        render(DashboardPageSnapshot(page: .control), model: model, width: 868, name: "page-charge-control-this-mac", to: url)
        // Nothing holds a limit (macOS's Charge Limit off, Plateau can't set it): the gauge is read-only
        // and says where to turn it on.
        render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-this-mac", to: url)
        // The same Mac with macOS's own Charge Limit at 80%, as found on 2026-12-17. Plateau's saved
        // setting is deliberately different (60%) to show that macOS's number is the one in force.
        model.previewMacOSLimit = 80
        model.settings.chargeLimit = 60
        model.controller = ChargeController()
        model.sim = SimulatedBattery(charge: 80, pluggedIn: true, temperatureC: 26)
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-macos-limit", to: url)
        render(PopoverView(), model: model, width: 348, name: "popover-macos-limit-dark", to: url, dark: true)
        render(DashboardPageSnapshot(page: .control), model: model, width: 868, name: "page-charge-control-macos-limit", to: url)
        render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-macos-limit", to: url)
        render(DashboardPageSnapshot(page: .calibration), model: model, width: 868, name: "page-calibration-macos-limit", to: url)
        render(DashboardPageSnapshot(page: .hardware), model: model, width: 868, name: "page-hardware-macos-limit", to: url)
        // The same, once `macOSChargeLimit` is enabled and Plateau has set 85% (pretend: no helper here).
        model.previewMacOSLimitWritable = true
        model.previewMacOSLimit = 85
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-macos-limit-settable", to: url)
        render(DashboardPageSnapshot(page: .control), model: model, width: 868, name: "page-charge-control-macos-limit-settable", to: url)
        model.previewMacOSLimitWritable = false

        // Monitoring only: what this Mac really shows today. macOS's Charge Limit holds 80%, the helper
        // isn't installed, and the app draws it as normal mode would (banner, footer, helper status).
        // Same fixture as above; still nothing is read or controlled.
        model.previewMacOSLimit = 80
        model.controller = ChargeController()
        model.sim = SimulatedBattery(charge: 80, pluggedIn: true, temperatureC: 27)
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-monitoring-only", to: url, asNormal: true)
        render(PopoverView(), model: model, width: 348, name: "popover-monitoring-only-dark", to: url, dark: true, asNormal: true)
        for page in [DashboardPage.overview, .control, .calibration, .hardware] {
            render(DashboardPageSnapshot(page: page), model: model, width: 868, name: "page-\(slug(page))-monitoring-only", to: url, asNormal: true)
            render(DashboardPageSnapshot(page: page), model: model, width: 868, name: "page-\(slug(page))-monitoring-only-dark", to: url, dark: true, asNormal: true)
        }
        // What the Schedule form and the Shortcuts links say about this Mac's actions.
        for page in [DashboardPage.schedule, .shortcuts] {
            render(DashboardPageSnapshot(page: page), model: model, width: 868, name: "page-\(slug(page))-monitoring-only", to: url, asNormal: true)
            render(DashboardPageSnapshot(page: page), model: model, width: 868, name: "page-\(slug(page))-monitoring-only-dark", to: url, dark: true, asNormal: true)
        }
        // Hardware & Safety with its technical details open.
        render(HardwarePage(technicalOpen: true).padding(Space.xxl).frame(maxWidth: 780, alignment: .leading).tint(Theme.plateau),
               model: model, width: 868, name: "page-hardware-technical-open", to: url, asNormal: true)
        // The helper installed and running, its checks not all through: one waiting, one failed. Made-up
        // statuses; no helper is asked. Badges name the check each feature waits for.
        do {
            let stamp = AppModel.machineStamp, now = Date()
            model.setup = SetupStatus(features: [
                SetupFeatureState(feature: .powerMetrics, consented: true),
                SetupFeatureState(feature: .powerMode, consented: true),
                SetupFeatureState(feature: .adapterControl, consented: true, record: CheckRecord(
                    feature: .adapterControl, result: .failed, detail: "the charger kept charging with the key set to off", stamp: stamp,
                    checkVersion: SetupFeature.adapterControl.checkVersion, helperSource: "render", finishedAt: now.addingTimeInterval(-3600))),
                SetupFeatureState(feature: .macOSChargeLimit, consented: true)])
            render(DashboardPageSnapshot(page: .hardware), model: model, width: 868, name: "page-hardware-helper-waiting", to: url, asNormal: true)
            render(DashboardPageSnapshot(page: .hardware), model: model, width: 868, name: "page-hardware-helper-waiting-dark", to: url, dark: true, asNormal: true)
            render(PopoverView(), model: model, width: 348, name: "popover-helper-waiting", to: url, asNormal: true)
            render(DashboardPageSnapshot(page: .control), model: model, width: 868, name: "page-charge-control-helper-waiting", to: url, asNormal: true)
            model.setup = nil
        }
        // The lower half of the popover (battery details, power flow), which the 640 pt cap scrolls away.
        model.popoverLayout.move(.stats, by: -4)
        model.popoverLayout.move(.powerFlow, by: -3)
        render(PopoverView(), model: model, width: 348, name: "popover-monitoring-only-details-first", to: url, asNormal: true)
        model.popoverLayout = PopoverLayout()
        model.tick(advanceSimulation: false)
        // Below macOS's limit and macOS hasn't resumed charging: the battery isn't charging, and nothing
        // may say it is.
        // Plateau allows charging (so it counts as enforced); the pretend battery is made to sit still, as
        // a real one does while macOS waits to resume, by reading it once with charging held off.
        model.controller = ChargeController()
        model.sim = SimulatedBattery(charge: 78, pluggedIn: true, temperatureC: 27)
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        model.sim.apply(ControlOutput(allowCharging: false, adapterEnabled: true, mode: .holding, reason: ""))
        model.snapshot = model.sim.snapshot(at: Date())
        render(PopoverView(), model: model, width: 348, name: "popover-monitoring-only-below-limit", to: url, asNormal: true)
        // Above macOS's limit (it was raised for a trip and set back): macOS isn't charging, and the
        // reason line must say "above the limit", not "at the limit".
        model.sim = SimulatedBattery(charge: 85, pluggedIn: true, temperatureC: 27)
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(PopoverView(), model: model, width: 348, name: "popover-monitoring-only-above-limit", to: url, asNormal: true)
        model.previewMacOSLimit = nil
        model.settings.chargeLimit = 80
        model.previewProbe = nil

        // Setting up on this Mac, from made-up statuses (nothing is asked of a helper): mid-check with
        // the popover's banner, all on, one failed. Drawn as this Mac with macOS's 80% limit, so the
        // footer shows the helper that runs the checks and the limit's row has a limit to read.
        do {
            model.previewProbe = HardwareProbe(smcAvailable: true, adapterControl: .chie)
            model.previewMacOSLimit = 80
            defer { model.previewProbe = nil; model.previewMacOSLimit = nil }
            model.sim = SimulatedBattery(charge: 80, pluggedIn: true, temperatureC: 27)
            model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
            let stamp = AppModel.machineStamp, now = Date()
            func state(_ f: SetupFeature, _ r: CheckResultKind?, _ detail: String? = nil) -> SetupFeatureState {
                SetupFeatureState(feature: f, consented: true, record: r.map {
                    CheckRecord(feature: f, result: $0, detail: detail, stamp: stamp, checkVersion: f.checkVersion,
                                helperSource: "render", finishedAt: now.addingTimeInterval(-3600))
                })
            }
            func trial(_ days: Double, passedBefore: Bool) -> WritePolicy.Trial {
                .init(stamp: stamp, since: Date().timeIntervalSince1970 - days * 86_400, passedBefore: passedBefore)
            }
            // The limit works from the start, on trial, while the other checks run.
            func limitOnTrial(_ on: Bool) {
                model.previewLimitTrial = on ? trial(0, passedBefore: false) : nil
                model.previewMacOSLimitWritable = on
                model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
            }
            limitOnTrial(true)
            model.setup = SetupStatus(running: RunningCheck(feature: .adapterControl, startedAt: now.addingTimeInterval(-130)),
                                      features: [state(.powerMetrics, .passed), state(.powerMode, .passed), state(.adapterControl, nil),
                                                 state(.macOSChargeLimit, nil)])
            render(SetupSection(), model: model, width: 868, name: "setup-mid-check", to: url, asNormal: true)
            render(SetupSection(), model: model, width: 868, name: "setup-mid-check-dark", to: url, dark: true, asNormal: true)
            render(PopoverView(), model: model, width: 348, name: "popover-setup-check", to: url, asNormal: true)
            render(PopoverView(), model: model, width: 348, name: "popover-setup-check-dark", to: url, dark: true, asNormal: true)
            render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-setup-check", to: url, asNormal: true)
            model.setup?.running = RunningCheck(feature: .macOSChargeLimit, startedAt: now.addingTimeInterval(-200))
            render(PopoverView(), model: model, width: 348, name: "popover-limit-check", to: url, asNormal: true)
            limitOnTrial(false)
            model.setup = SetupStatus(features: SetupFeature.allCases.map { state($0, .passed) })
            render(SetupSection(), model: model, width: 868, name: "setup-all-on", to: url, asNormal: true)
            render(SetupSection(), model: model, width: 868, name: "setup-all-on-dark", to: url, dark: true, asNormal: true)
            model.setup = SetupStatus(features: [state(.powerMetrics, .passed), state(.powerMode, .passed),
                                                 state(.adapterControl, .failed, "the charger kept charging with the key set to off"),
                                                 state(.macOSChargeLimit, nil)])
            limitOnTrial(true)
            render(SetupSection(), model: model, width: 868, name: "setup-one-failed", to: url, asNormal: true)
            render(SetupSection(), model: model, width: 868, name: "setup-one-failed-dark", to: url, dark: true, asNormal: true)
            limitOnTrial(false)
            // After a macOS update, with the limit's check still to pass on the new build: the person's step
            // (macOS's limit is off), then one Plateau waits for.
            let older = (stamp.components(separatedBy: " macOS ").first ?? "Mac") + " macOS before"
            var updated = state(.macOSChargeLimit, .passed)
            updated.record?.stamp = older
            model.setup = SetupStatus(features: [state(.powerMetrics, .passed), state(.powerMode, .passed), state(.adapterControl, .passed), updated])
            model.previewMacOSLimit = nil
            model.sim = SimulatedBattery(charge: 96, pluggedIn: true, temperatureC: 29)
            model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
            render(PopoverView(), model: model, width: 348, name: "popover-macos-updated-step", to: url, asNormal: true)
            render(PopoverView(), model: model, width: 348, name: "popover-macos-updated-step-dark", to: url, dark: true, asNormal: true)
            render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-macos-updated-step", to: url, asNormal: true)
            model.previewMacOSLimit = 90
            model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
            render(PopoverView(), model: model, width: 348, name: "popover-macos-updated-waiting", to: url, asNormal: true)
            render(PopoverView(), model: model, width: 348, name: "popover-macos-updated-waiting-dark", to: url, dark: true, asNormal: true)
            model.sim = SimulatedBattery(charge: 88, pluggedIn: false, temperatureC: 27)
            model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
            render(PopoverView(), model: model, width: 348, name: "popover-macos-updated-unplugged", to: url, asNormal: true)
            for (name, percent) in [("ready", 80.0), ("not-ready", 70.0)] {
                let battery = SimulatedBattery(charge: percent, pluggedIn: true, temperatureC: 27).snapshot(at: now)
                let limit = SystemChargeLimit(.limits([.init(soc: 80, reason: "manualChargeLimit", terminated: false)]))
                render(MacOSUpdateBanner(notice: .failed(.macOSChargeLimit, battery: battery, limit: limit, busy: false)).padding(Space.l),
                       model: model, width: 348, name: "banner-macos-updated-failed-\(name)", to: url, asNormal: true)
            }
            // The limit on trial: after a macOS update (popover and dashboard), after an install, and overdue.
            model.previewMacOSLimit = 80
            model.previewMacOSLimitWritable = true
            model.previewLimitTrial = trial(0, passedBefore: true)
            model.sim = SimulatedBattery(charge: 80, pluggedIn: true, temperatureC: 27)
            model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
            render(PopoverView(), model: model, width: 348, name: "popover-trial-updated", to: url, asNormal: true)
            render(PopoverView(), model: model, width: 348, name: "popover-trial-updated-dark", to: url, dark: true, asNormal: true)
            render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-trial-updated", to: url, asNormal: true)
            model.previewLimitTrial = trial(0, passedBefore: false)
            model.setup?.features[3].record = nil
            model.sim = SimulatedBattery(charge: 62, pluggedIn: true, temperatureC: 27)
            model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
            render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-trial-new", to: url, asNormal: true)
            render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-trial-new-dark", to: url, dark: true, asNormal: true)
            render(SetupSection(), model: model, width: 868, name: "setup-trial-new", to: url, asNormal: true)
            model.previewLimitTrial = trial(16, passedBefore: false)
            render(PopoverView(), model: model, width: 348, name: "popover-trial-overdue", to: url, asNormal: true)
            render(DashboardPageSnapshot(page: .overview), model: model, width: 868, name: "page-overview-trial-overdue", to: url, asNormal: true)
            model.previewLimitTrial = trial(0, passedBefore: true)
            render(LimitTrialBanner(note: .of(trial(0, passedBefore: true), overdue: false, limitOff: true, wait: .noLimitSet), offersCheck: false).padding(Space.l),
                   model: model, width: 348, name: "banner-trial-limit-off", to: url, asNormal: true)
            model.previewLimitTrial = nil
            model.previewMacOSLimitWritable = false
            model.setup?.features[3].record = CheckRecord(feature: .macOSChargeLimit, result: .refused, detail: CheckRecord.limitNotKept, stamp: stamp, checkVersion: 1,
                                                          helperSource: "render", finishedAt: now)
            render(PopoverView(), model: model, width: 348, name: "popover-trial-not-kept", to: url, asNormal: true)
            model.setup = nil
        }

        // Full window chrome (sidebar + detail) once.
        model.controller = ChargeController()
        model.sim = SimulatedBattery(charge: 78, pluggedIn: true, temperatureC: 31)
        model.tick(advanceSimulation: false); model.tick(advanceSimulation: false)
        render(DashboardView(), model: model, width: 1040, height: 760, name: "dashboard-window", to: url)
        // The answer to a button press, pinned under the banner.
        model.lastActionMessage = "Top up didn't start: plug in the charger first."
        render(DashboardView(), model: model, width: 1040, height: 760, name: "dashboard-window-message", to: url)
        model.lastActionMessage = nil
        // Reads failing with no reading left: the solid warning is pinned.
        let kept = model.snapshot
        model.snapshot = nil
        model.batteryReadFailing = true
        render(DashboardView(), model: model, width: 1040, height: 760, name: "dashboard-window-unreadable", to: url)
        model.batteryReadFailing = false
        model.snapshot = kept
        // The first-launch offer to install the helper, as its sheet shows over the dashboard.
        render(HelperPromptSheet(install: {}, skip: {}), model: model, width: 480, name: "helper-prompt", to: url)
        render(HelperPromptSheet(install: {}, skip: {}), model: model, width: 480, name: "helper-prompt-dark", to: url, dark: true)
        print("Rendered snapshots to \(url.path)")
    }

    private static func slug(_ page: DashboardPage) -> String {
        page.rawValue.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "&", with: "and")
    }

    /// - Parameter asNormal: draw a `previewProbe` preview as normal mode would (Monitoring only).
    private static func render<V: View>(_ view: V, model: AppModel, width: CGFloat, height: CGFloat? = nil,
                                        name: String, to dir: URL, dark: Bool = false, busy: Bool = false, asNormal: Bool = false,
                                        hovered: Bool = false) {
        // `busy` approximates the menu-bar window's translucency over a cluttered desktop: a striped,
        // colourful backdrop under a regular material. The real window's blur isn't reproduced exactly.
        let root = view.environment(model).environment(\.plateauRenderAsNormalMode, asNormal)
            .environment(\.plateauRenderHovered, hovered)
            .environment(\.plateauPopoverHeightCap, PopoverView.renderHeightCap).frame(width: width, height: height)
            .background {
                if busy {
                    // Off-screen capture doesn't draw materials, so approximate the menu-bar window:
                    // the desktop blurred, under the window colour at about 72% opacity.
                    ZStack { BusyBackdrop().blur(radius: 18); Color(nsColor: .windowBackgroundColor).opacity(0.72) }
                } else {
                    Color(nsColor: .windowBackgroundColor)
                }
            }
        let host = NSHostingView(rootView: root)
        let size = height.map { CGSize(width: width, height: $0) } ?? CGSize(width: width, height: max(100, host.fittingSize.height))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        // Views that size themselves after measuring (the popover's scrolling middle) take a few passes, and the
        // fitting size lags one behind: fit until it's the same twice.
        var same = 0
        for _ in 0..<12 where height == nil && same < 2 {
            host.layoutSubtreeIfNeeded()
            let settled = CGSize(width: width, height: max(100, host.fittingSize.height))
            same = settled == host.frame.size ? same + 1 : 0
            if same == 0 {
                host.frame = CGRect(origin: .zero, size: settled)
                window.setContentSize(settled)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        window.orderOut(nil)
    }
}

/// A dashboard page without the split-view chrome: the same PageShell the window uses.
private struct DashboardPageSnapshot: View {
    let page: DashboardPage
    var body: some View { PageShell(page: page) }
}

/// A deliberately cluttered backdrop for contrast checks: saturated stripes and stray text.
private struct BusyBackdrop: View {
    var body: some View {
        Canvas { ctx, size in
            let colors: [Color] = [.red, .orange, .yellow, .green, .blue, .purple, .pink, .black, .white]
            var i = 0
            var x: CGFloat = -size.height
            while x < size.width {
                var p = Path()
                p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0))
                p.addLine(to: CGPoint(x: x + size.height + 26, y: 0)); p.addLine(to: CGPoint(x: x + 26, y: size.height))
                ctx.fill(p, with: .color(colors[i % colors.count]))
                x += 26; i += 1
            }
            for row in stride(from: 10.0, to: size.height, by: 60) {
                ctx.draw(Text("Desktop clutter 12:34 Inbox (3)").font(.system(size: 22, weight: .bold)).foregroundStyle(.white),
                         at: CGPoint(x: size.width / 2, y: row))
            }
        }
    }
}
