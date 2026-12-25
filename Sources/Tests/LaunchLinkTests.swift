import CryptoKit
import Foundation
import Testing

/// A person clicks a `plateau://` link or runs a shortcut while Plateau is closed: macOS opens Plateau with it.
@Suite("A link that opens Plateau waits for the helper's first answer")
@MainActor
struct LaunchLinkTests {
    /// Launched by `link`, with a helper that takes half a second to answer. Returns what was asked.
    private func launch(with link: String, limit: FakeMacOSLimit?, installed: Bool = true) throws -> (FakeMac, AppModel, Box<[String]>) {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, macOSChargeLimit: limit != nil), macOSLimit: limit)
        mac.level.percent = 70
        mac.replyDelay = 0.5
        mac.installed = installed
        var hooks = mac.hooks
        hooks.readSystemLimit = { limit?.limitReading ?? SystemChargeLimit(.none) }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        let asked = Box<[String]>([])
        model.confirmLink = { asked.value.append($0); return true }
        model.openLink(try #require(URL(string: link)))     // before `start`, as macOS sends it
        #expect(asked.value.isEmpty)
        model.start()
        #expect(asked.value.isEmpty == installed, "nothing to wait for without a helper")
        return (mac, model, asked)
    }

    @Test func aTopUpLinkStartsIt() throws {
        let (mac, model, asked) = try launch(with: "plateau://topup", limit: FakeMacOSLimit())
        defer { withExtendedLifetime(mac) {} }
        mac.run(5, model: model)
        model.followWaitingLinks()
        #expect(asked.value == ["Top up to 100%"])
        #expect(model.controller.topUpActive)
        #expect(model.lastActionMessage == nil)
        model.followWaitingLinks()
        #expect(asked.value.count == 1, "followed once")
    }

    @Test func aLimitLinkSetsIt() throws {
        let limit = FakeMacOSLimit()
        let (mac, model, asked) = try launch(with: "plateau://limit/60", limit: limit)
        defer { withExtendedLifetime(mac) {} }
        mac.run(5, model: model)
        model.followWaitingLinks()
        mac.run(10, model: model)
        #expect(asked.value == ["Set the charge limit to 60%"])
        #expect(limit.values.limit == 60)
    }

    @Test func withoutAHelperItIsAnsweredAtOnce() throws {
        let (mac, model, _) = try launch(with: "plateau://topup", limit: nil, installed: false)
        defer { withExtendedLifetime(mac) {} }
        #expect(model.lastActionMessage?.hasPrefix("Top up didn't start") == true)
    }

    @Test func anUnreadableBatteryHoldsItUpForSecondsOnly() throws {
        let mac = FakeMac()
        mac.batteryUnreadable = true
        let model = mac.launch()
        model.openLink(try #require(URL(string: "plateau://topup")))
        #expect(model.lastActionMessage == nil)
        mac.now += AppModel.linkWait
        model.confirmLink = { _ in true }
        model.followWaitingLinks()
        #expect(model.lastActionMessage?.hasPrefix("Top up didn't start") == true)
    }
}

@Suite("Plateau moved while it's open")
@MainActor
struct MovedAppTests {
    /// Dragged from Downloads to Applications while it runs. Never calls `run`, which asks for a real password.
    @Test func theHelperButtonsSayWhyTheyWait() throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-moved-\(UUID().uuidString)")
        let folder = place.appendingPathComponent("Downloads/Helper")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        for f in OsascriptAdminRunner.requiredFiles { try Data(f.utf8).write(to: folder.appendingPathComponent(f)) }
        let digest = SHA256.hash(data: Data("com.plateau.helper".utf8)).map { String(format: "%02x", $0) }.joined()
        let runner = OsascriptAdminRunner(helperFolder: folder, compiledSHA256: digest)
        #expect(runner.unavailableReason == nil)
        try FileManager.default.moveItem(at: place.appendingPathComponent("Downloads"), to: place.appendingPathComponent("Applications"))
        #expect(runner.unavailableReason == "Plateau was moved or replaced while it was open. Quit it and open it again.")
    }
}
