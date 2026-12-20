import Foundation
import Testing

/// Architect 8: the app and the helper each probe the SMC; the app used to ignore the helper's. Now,
/// while the helper is connected, its control mechanisms win (it runs as root and is what writes).
@Suite("The app goes by the helper's probe for what the helper controls")
@MainActor
struct HelperProbeTests {
    /// The app, as a normal user, couldn't read the charger key; the helper, as root, could.
    let appOwn = HardwareProbe(smcAvailable: true, temperatureKeys: ["TB0T"], systemPowerKey: "PSTR",
                               keyReport: ["CHIE": "absent", "TB0T": "flt / 4 B"])
    let helpers = HardwareProbe(smcAvailable: true, chargeInhibit: nil, adapterControl: .chie, magsafeLED: true,
                                temperatureKeys: ["TB0T", "TB1T"], systemPowerKey: nil,
                                keyReport: ["CHIE": "hex_ / 1 B", "ACLC": "ui8 / 1 B", "TB0T": "absent"])

    @Test func theHelpersControlsWinTheAppsReadingsStay() {
        let p = appOwn.preferringControls(of: helpers)
        #expect(p.adapterControl == .chie && p.magsafeLED && p.chargeInhibit == nil)
        #expect(p.temperatureKeys == ["TB0T"] && p.systemPowerKey == "PSTR", "what the app reads itself stays its own")
        #expect(p.keyReport == ["CHIE": "hex_ / 1 B", "ACLC": "ui8 / 1 B", "TB0T": "flt / 4 B"])
        #expect(appOwn.preferringControls(of: nil) == appOwn)
        #expect(appOwn.preferringControls(of: HardwareProbe.none) == appOwn, "a helper without the SMC says nothing")
        // Where the helper found nothing, the app's own finding stays (the helper may not have looked again).
        let appSawMore = HardwareProbe(smcAvailable: true, chargeInhibit: .chte, adapterControl: .chie, magsafeLED: true)
        let merged = appSawMore.preferringControls(of: HardwareProbe(smcAvailable: true))
        #expect(merged.adapterControl == .chie && merged.chargeInhibit == .chte && merged.magsafeLED)
        // Where both found one, the helper's wins.
        #expect(appSawMore.preferringControls(of: HardwareProbe(smcAvailable: true, adapterControl: .ch0i)).adapterControl == .ch0i)
    }

    /// E5 through the app: the helper couldn't read CHIE when it started; the app can now. The app offers
    /// Discharge from its own probe, the helper finds the key when the write needs it, and its replies
    /// carry it from then on.
    @Test func aKeyTheHelperCouldntReadAtStartIsStillReachableFromTheApp() {
        let mac = FakeMac(unreadableAtStart: ["CHIE"])
        mac.smc.unreadableKeys = []
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        #expect(model.helper == .connected)
        #expect(mac.service.controller!.probe.adapterControl == nil, "the helper hasn't looked again yet")
        #expect(model.probe.adapterControl == .chie)
        #expect(model.feature("Discharge / automatic discharge")?.state == .works)
        #expect(model.startDischarge(to: 60) == nil)
        mac.run(5, model: model)
        #expect(mac.chargerOff, "the helper found CHIE when the write needed it")
        #expect(mac.service.controller!.probe.adapterControl == .chie)
        model.stopDischarge()
        mac.run(10, model: model)
        #expect(!mac.chargerOff)
    }

    @Test func theLinkOffersTheHelpersProbeOnlyWhileConnected() {
        var link = HelperLink()
        #expect(link.probeFromHelper == nil)
        link.absorb(HelperResponse(ok: true, probe: helpers, policy: .disabled), now: Date())
        #expect(link.probeFromHelper == helpers)
        link.absorbFailure("timed out", notInstalled: false)
        #expect(link.probeFromHelper == nil)
        link.absorb(HelperResponse(ok: true, policy: .disabled), now: Date())
        #expect(link.probeFromHelper == helpers, "a reply without a probe keeps the last one")
        link.markNotInstalled()
        link.absorb(HelperResponse(ok: true, policy: .disabled), now: Date())
        #expect(link.probeFromHelper == nil, "gone with the helper")
    }

    @Test func theModelUsesItWhileConnectedAndItsOwnOtherwise() {
        let mac = FakeMac()
        var hooks = mac.hooks
        hooks.probe = appOwn                     // the app's own probe saw no charger key
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        #expect(model.helper == .connected)
        #expect(model.probe.adapterControl == .chie, "the helper's probe found it")
        #expect(model.feature("Discharge / automatic discharge")?.state == .works)
        #expect(model.startDischarge(to: 60) == nil && mac.chargerOff)
        model.stopDischarge()
        mac.run(5, model: model)
        mac.installed = false
        mac.run(35, model: model)
        #expect(model.helper == .notInstalled)
        #expect(model.probe == appOwn, "without the helper, the app's own probe")
    }

    @Test func theSimulationKeepsItsPretendMac() {
        let model = AppModel(launchMode: .simulationOnly, persist: false)
        #expect(model.probe == AppModel.demoProbe)
    }
}
