import Foundation
import Testing

@Suite("Updating from 0.3.0, and words that follow the limit")
@MainActor
struct UpgradeTests {
    /// Updated from 0.3.0, helper not yet: neither charging check has passed, Energy Mode's has.
    @Test func theBannerDoesntCallAnOlderHelperThatAnswersOff() {
        let m = PausingMac(limit: 80, percent: 60, policy: WritePolicy(powerMode: true)), model = m.model
        #expect(HelperSetupState.from(unused: false, connection: model.helper, helperBuild: "0.3.0's", ours: BuildInfo.helperSource,
                                      filesInstalled: true) == .differentCode)
        #expect(!model.canUse(.chargeLimit) && !model.canUse(.discharge), "the banner shows")
        #expect(model.canSwitchEnergyMode, "yet Plateau does change something")
        #expect(!model.otherVersionWords.contains("changes nothing"))
        #expect(model.otherVersionWords.hasPrefix(model.chargingWaitWords))
        #expect(model.otherVersionWords.hasSuffix("update it too."))
    }

    /// The limit is back while calibration discharges, so no screen says it's lifted for the whole run.
    @Test func calibrationsWordsSayWhenTheLimitIsLifted() {
        let m = PausingMac(limit: 80, percent: 98), model = m.model
        model.startCalibration(); m.run(10)
        #expect(m.prefs.values.limit == 100, "charging")
        m.mac.level.percent = 100; m.mac.charging = false; m.mac.amperageMA = 0; m.run(30)
        #expect(model.controller.calibration?.phase == .dischargeToLow)
        #expect(m.prefs.values.limit == 80, "discharging")
        #expect(model.feature(.calibration)?.detail.contains("for the run") == false)
    }

    /// Calibration's last step, with the helper's answers lost from the moment the battery is full again.
    @Test(arguments: [0.0, 5, 10, 15, 20, 30, 60])
    func theLastStepIsntCutShortByLostReplies(_ after: Double) {
        let m = PausingMac(limit: 80, percent: 98)
        m.model.startCalibration()
        m.model.controller.calibration?.phase = .rechargeToFull
        m.run(30); m.reach(99); m.run(90)
        m.mac.level.percent = 100; m.mac.charging = false; m.mac.amperageMA = 0
        if after > 0 { m.run(after) }
        m.gate.losesReply = { _ in true }
        m.run(60)
        m.gate.losesReply = nil
        m.run(120)
        #expect(m.model.controller.lastCalibrationCompleted == nil, "still at 100%, the limit is 80%")
    }

    /// macOS says nothing on battery, but the helper names the limit chosen: the notice mustn't name an older one.
    @Test func theSilenceNoticeAgreesWithTheLimitShown() {
        let m = PausingMac(limit: 80, percent: 60), model = m.model
        m.run(60)
        m.mac.cablePluggedIn = false; m.mac.charging = false; m.mac.amperageMA = -2000; m.run(90)
        m.prefs.values.limit = 90; m.prefs.notifyChanged()      // System Settings
        m.run(120)
        #expect(model.macOSLimitFromEarlierReport && model.limitInForce == 90)
        #expect(!model.notices.contains { $0.contains("80%") }, "\(model.notices)")
    }

    /// Removes from the saved state what 0.3.0 didn't write.
    private func as030(_ m: PausingMac, _ change: (inout [String: Any]) -> Void = { _ in }) throws {
        let store = m.storage.defaults as! MemoryStateStore
        let saved = try #require(store.data(forKey: "plateau.state"))
        var raw = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        raw["scheduleZone"] = nil
        var controller = try #require(raw["controller"] as? [String: Any])
        if var run = controller["calibration"] as? [String: Any] { run["progress"] = nil; controller["calibration"] = run }
        change(&controller)
        raw["controller"] = controller
        store.set(try JSONSerialization.data(withJSONObject: raw), forKey: "plateau.state")
    }

    /// A schedule and settings saved by 0.3.0.
    @Test func savedStateFrom030Loads() throws {
        let m = PausingMac(limit: 80, percent: 60)
        m.model.settings.automaticDischarge = true
        m.model.addTask(ScheduledTask(action: .setChargeLimit(90), start: m.mac.now.addingTimeInterval(600), rule: .daily))
        m.model.shutdown()
        try as030(m)
        m.mac.now += 60
        m.relaunch(); m.run(30)
        #expect(m.model.settings.automaticDischarge && m.model.tasks.count == 1 && m.model.taskLog.isEmpty)
        #expect(m.prefs.values.limit == 80 && m.model.lastActionMessage == nil)
        m.run(600)
        #expect(m.prefs.values.limit == 90)
        #expect(m.model.taskLog.map(\.outcome) == ["Done"])
    }

    /// 0.3.0 force quit in a charge step: the run and the limit to put back both survive the update.
    @Test func aChargeStepOf030GoesOnAfterTheUpdate() throws {
        let m = PausingMac(limit: 80, percent: 85)
        m.model.startCalibration(); m.run(60); m.model.persist()
        try as030(m)
        m.mac.now += 600
        m.relaunch(); m.run(30)
        #expect(m.model.controller.calibration?.phase == .chargeToFull && m.model.controller.macOSLimitLiftedFrom == 80)
        #expect(m.prefs.values.limit == 100 && m.model.limitInForce == 80)
        m.model.stopCalibration(); m.run(30)
        #expect(m.prefs.values.limit == 80)
    }

    /// 0.3.0 kept the limit at 100% in the discharge steps too. Force quit there, then updated: it goes back.
    @Test func aDischargeStepOf030GetsItsLimitBackAfterTheUpdate() throws {
        let m = PausingMac(limit: 80, percent: 98)
        m.model.startCalibration(); m.run(30)
        m.mac.level.percent = 100; m.mac.charging = false; m.mac.amperageMA = 0; m.run(30)
        m.mac.level.percent = 95; m.mac.amperageMA = -2000; m.run(60)
        #expect(m.model.controller.calibration?.phase == .dischargeToLow)
        m.model.persist()
        m.prefs.values.limit = 100; m.prefs.notifyChanged()
        try as030(m) { $0["macOSLimitLiftedFrom"] = 80; $0["macOSLimitLiftedTo"] = 100 }
        m.mac.now += 600
        m.relaunch(); m.run(60)
        #expect(m.prefs.values.limit == 80 && m.model.controller.macOSLimitLiftedFrom == nil)
        #expect(m.model.controller.calibration?.phase == .dischargeToLow && m.mac.chargerOff)
        #expect(m.model.limitInForce == 80 && m.model.lastActionMessage == nil, "\(m.model.lastActionMessage ?? "")")
    }

    /// The helper gone before the battery is full, so macOS really still holds 100% when the last step comes.
    @Test(arguments: [60.0, 600]) func theLastStepWithTheHelperGone(_ away: Double) {
        let m = PausingMac(limit: 80, percent: 98)
        m.model.startCalibration()
        m.model.controller.calibration?.phase = .rechargeToFull
        m.run(30); m.reach(99); m.run(90)
        m.mac.helperDown = true; m.run(15)
        m.mac.level.percent = 100; m.mac.charging = false; m.mac.amperageMA = 0; m.run(away)
        m.mac.helperDown = false; m.run(120)
        #expect(m.prefs.values.limit == 80, "the limit goes back whatever the run did")
    }
}
