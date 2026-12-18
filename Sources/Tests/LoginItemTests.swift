import Foundation
import Testing

@MainActor
final class FakeLoginItem: LoginItemControl {
    var state: LoginItemState = .off
    var registers = 0, unregisters = 0
    var failWith: Error?
    var approvalNeeded = false
    func register() throws {
        registers += 1
        if let failWith { throw failWith }
        state = approvalNeeded ? .needsApproval : .on
    }
    func unregister() throws {
        unregisters += 1
        if let failWith { throw failWith }
        state = .off
    }
}

@Suite("Open at login")
@MainActor
struct LoginItemTests {
    func start(_ item: FakeLoginItem?, mode: LaunchMode = .normal) -> (FakeMac, AppModel) {
        let mac = FakeMac()
        var hooks = mac.hooks
        hooks.loginItem = item
        let model = AppModel(launchMode: mode, persist: false, hooks: hooks)
        model.start()
        return (mac, model)
    }

    @Test func nothingIsRegisteredUntilTheSwitchIsFlipped() {
        let item = FakeLoginItem()
        let (mac, model) = start(item)
        mac.run(60, model: model)
        #expect(item.registers == 0 && item.unregisters == 0)
        #expect(model.loginItemState == .off)
        withExtendedLifetime(mac) {}
    }

    @Test func flippingItOnAndOff() {
        let item = FakeLoginItem()
        let (mac, model) = start(item)
        model.setOpenAtLogin(true)
        #expect(item.registers == 1 && model.loginItemState == .on)
        model.setOpenAtLogin(false)
        #expect(item.unregisters == 1 && model.loginItemState == .off)
        withExtendedLifetime(mac) {}
    }

    @Test func approvalInSystemSettingsIsShown() {
        let item = FakeLoginItem()
        item.approvalNeeded = true
        let (mac, model) = start(item)
        model.setOpenAtLogin(true)
        #expect(model.loginItemState == .needsApproval)
        withExtendedLifetime(mac) {}
    }

    @Test func aFailureSaysSoAndShowsTheRealState() {
        let item = FakeLoginItem()
        item.failWith = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
        let (mac, model) = start(item)
        model.setOpenAtLogin(true)
        #expect(model.loginItemState == .off)
        #expect(model.lastActionMessage == "Couldn't add Plateau to your login items: Operation not permitted")
        withExtendedLifetime(mac) {}
    }

    @Test func aChangeMadeInSystemSettingsShowsOnRefresh() {
        let item = FakeLoginItem()
        let (mac, model) = start(item)
        item.state = .on
        model.refreshLoginItem()
        #expect(model.loginItemState == .on)
        withExtendedLifetime(mac) {}
    }

    @Test func unavailableWithoutALoginItem() {
        let (mac, model) = start(nil)
        model.setOpenAtLogin(true)
        guard case .unavailable = model.loginItemState else { Issue.record("got \(model.loginItemState)"); return }
        withExtendedLifetime(mac) {}
    }
}
