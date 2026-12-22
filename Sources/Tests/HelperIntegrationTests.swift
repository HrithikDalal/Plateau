import Foundation
import Darwin
import Testing

// App ↔ helper wiring, without hardware, root or the real socket path:
//  * HelperLink: what the app sends and when, and what replies mean
//  * HelperService: the daemon's decisions (watchdog, sleep, terminate, Low Power Mode) on a fake SMC
//  * HelperSocketServer + HelperClient: a real Unix socket in a temp directory
//  * AppModel driven end to end against HelperService, with a battery that reports "unplugged" while
//    CHIE holds the charger off, as macOS did during the owner's verification runs.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let dischargeState = AppliedState(allowCharging: true, adapterEnabled: false)

private func reply(adapterEnabled: Bool, policy: WritePolicy = WritePolicy(adapterControl: true)) -> HelperResponse {
    HelperResponse(ok: true, applied: AppliedState(adapterEnabled: adapterEnabled), policy: policy, policyNote: "test")
}

private func tempDir() -> String {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-it-\(UUID().uuidString)").path
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}

private func makeController(_ smc: FakeSMC, policy: WritePolicy, level: BatteryLevel, dir: String,
                            macOSLimit: MacOSLimitAccess? = nil) -> SMCController {
    SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: policy, policyNote: "test",
                  store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false),
                  batteryPercent: { level.percent }, macOSLimit: macOSLimit)
}

final class BatteryLevel { var percent: Int? = 80 }

// MARK: - HelperLink (pure)

@Suite("Helper link: what the app sends and believes")
struct HelperLinkTests {
    @Test func sendsNothingUntilConnected() {
        var link = HelperLink()
        #expect(link.stateToSend(dischargeState, now: t0) == nil)
        link.absorb(reply(adapterEnabled: true), now: t0)
        #expect(link.connection == .connected)
        #expect(link.stateToSend(dischargeState, now: t0) == dischargeState)
    }

    @Test func sendsOnChangeAndEveryThirtySeconds() {
        var link = HelperLink()
        link.absorb(reply(adapterEnabled: true), now: t0)
        #expect(link.stateToSend(.safeDefault, now: t0) != nil)
        #expect(link.stateToSend(.safeDefault, now: t0 + 10) == nil)
        #expect(link.stateToSend(.safeDefault, now: t0 + 29.9) == nil)
        #expect(link.stateToSend(.safeDefault, now: t0 + 30) != nil)   // heartbeat
        #expect(link.stateToSend(dischargeState, now: t0 + 31) != nil)  // change
    }

    @Test func afterAFailureTheStatusIsAskedForAtOnce() {
        var link = HelperLink()
        link.absorb(reply(adapterEnabled: true), now: t0)
        #expect(!link.statusPollDue(lastCheck: t0, now: t0 + 20), "all well: every 30 s")
        #expect(link.statusPollDue(lastCheck: t0, now: t0 + 31))
        link.absorbFailure("no answer", notInstalled: false)
        #expect(link.statusPollDue(lastCheck: t0 + 20, now: t0 + 25), "after a failure: at the next tick 5 s on")
        #expect(!link.statusPollDue(lastCheck: t0 + 20, now: t0 + 22), "not faster: a hung helper would collect a queue")
    }

    @Test func heldOffOnlyWhenTheHelperConfirmsIt() {
        var link = HelperLink()
        link.absorb(reply(adapterEnabled: true), now: t0)
        _ = link.stateToSend(dischargeState, now: t0)
        #expect(!link.chargerHeldOff(now: t0))            // requested is not confirmed
        link.absorb(reply(adapterEnabled: false), now: t0)
        #expect(link.chargerHeldOff(now: t0 + 1))
        link.absorb(reply(adapterEnabled: true), now: t0 + 2)
        #expect(!link.chargerHeldOff(now: t0 + 2))
    }

    @Test func oneFailedReplyKeepsTheConfirmationUntilTheWatchdogWindow() {
        var link = HelperLink()
        link.absorb(reply(adapterEnabled: false), now: t0)
        link.absorbFailure("timed out", notInstalled: false)
        #expect(link.connection == .error("timed out"))
        #expect(link.policy == .disabled)
        #expect(link.chargerHeldOff(now: t0 + 60))
        #expect(!link.chargerHeldOff(now: t0 + HelperIPC.heartbeatTimeout))
        // Reconnected: the same state is sent again at once, not after the heartbeat interval.
        link.absorb(reply(adapterEnabled: false), now: t0 + 61)
        #expect(link.stateToSend(dischargeState, now: t0 + 61) == dischargeState)
    }

    @Test func sleepWakeAndHandBackForgetTheConfirmation() {
        for step in [0, 1, 2] {
            var link = HelperLink()
            link.absorb(reply(adapterEnabled: false), now: t0)
            _ = link.stateToSend(dischargeState, now: t0)
            switch step {
            case 0: link.willSleep()
            case 1: link.didWake()
            default: link.handBack()
            }
            #expect(!link.chargerHeldOff(now: t0 + 1))
            #expect(link.stateToSend(dischargeState, now: t0 + 1) == dischargeState)
        }
    }

    /// While the link is in error, the retry is an instruction (the last connected state, letting the
    /// charger back on: LinkErrorRetryTests); otherwise a status poll.
    @Test func whileInErrorTheRetryCarriesTheWantedState() {
        var link = HelperLink()
        #expect(link.pollRequest(wanted: dischargeState, now: t0).command == .status, "never connected: status")
        link.absorb(reply(adapterEnabled: false), now: t0)
        _ = link.stateToSend(dischargeState, now: t0)
        #expect(link.pollRequest(wanted: dischargeState, now: t0).command == .status, "connected: status")
        link.absorbFailure("timed out", notInstalled: false)
        let retry = link.pollRequest(wanted: .safeDefault, now: t0 + 5)
        #expect(retry.command == .apply && retry.state?.adapterEnabled == true, "in error: a Stop gets through")
        #expect(link.pollRequest(wanted: nil, now: t0 + 10).command == .status, "nothing wanted yet: status")
        // Still in error: stateToSend adds nothing to the retry slot.
        #expect(link.stateToSend(.safeDefault, now: t0 + 5) == nil)
        // The retry's reply brings the link back; the same state isn't sent twice.
        link.absorbFailure("timed out", notInstalled: false)
        _ = link.pollRequest(wanted: dischargeState, now: t0 + 10)
        link.absorb(reply(adapterEnabled: false), now: t0 + 11)
        // The retry carried the charger back on (the Stop above); the app wanting it off again is sent
        // only now the link is back, at once, and then counts as the heartbeat.
        #expect(link.stateToSend(dischargeState, now: t0 + 12) == dischargeState)
        #expect(link.stateToSend(dischargeState, now: t0 + 13) == nil, "sent once")
        #expect(link.stateToSend(dischargeState, now: t0 + 42) == dischargeState, "and again as the heartbeat")
        // Not installed: nothing but status. Another protocol: one reset (the only request it honours),
        // then status.
        link.markNotInstalled()
        #expect(link.pollRequest(wanted: dischargeState, now: t0 + 50).command == .status)
        link.markIncompatible(1)
        #expect(link.pollRequest(wanted: dischargeState, now: t0 + 55).command == .reset)
        #expect(link.pollRequest(wanted: dischargeState, now: t0 + 60).command == .status)
    }

    @Test func notInstalledResetsEverything() {
        var link = HelperLink()
        link.absorb(reply(adapterEnabled: false), now: t0)
        link.markNotInstalled()
        #expect(link.connection == .notInstalled && link.policy == .disabled)
        #expect(link.policyNote == HelperLink.notInstalledNote)
        #expect(!link.chargerHeldOff(now: t0))
    }
}

// MARK: - HelperService (daemon decisions)

@Suite("Helper service: watchdog, sleep and shutdown on a fake SMC")
struct HelperServiceTests {
    let dir = tempDir()

    func make(_ smc: FakeSMC, policy: WritePolicy = WritePolicy(adapterControl: true), level: BatteryLevel = BatteryLevel(),
              pmset: @escaping (Bool, PowerSourceScope) throws -> Int32 = { _, _ in Issue.record("pmset must not run"); return 1 }) -> HelperService {
        HelperService(controller: makeController(smc, policy: policy, level: level, dir: dir), now: t0, setLowPowerMode: pmset)
    }

    @Test func heartbeatLostRestoresTheChargerAfterNinetySeconds() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        let r = s.process(HelperRequest(command: .apply, state: dischargeState), now: t0)
        #expect(r.ok && r.applied?.adapterEnabled == false)
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        #expect(s.watchdogTick(now: t0 + 89).isEmpty)
        #expect(s.watchdogTick(now: t0 + 91) == [.heartbeatLost])
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        #expect(s.watchdogTick(now: t0 + 106).isEmpty)   // acts once
    }

    /// Only the controlling app's successful `apply` (its 30 s re-send) keeps a change alive. A status
    /// poll, a refused request or another command from the same user (a second copy, a script) doesn't.
    @Test func onlyASuccessfulApplyCountsAsContact() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        _ = s.process(HelperRequest(command: .apply, state: dischargeState), now: t0)
        _ = s.process(HelperRequest(command: .status), now: t0 + 60)
        _ = s.process(HelperRequest(command: .setLowPowerMode, lowPowerMode: true, lowPowerModeSource: .battery), now: t0 + 70)
        _ = s.process(HelperRequest(command: .apply), now: t0 + 80)     // no state: refused
        #expect(s.watchdogTick(now: t0 + 95) == [.heartbeatLost])
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
    }

    @Test func theAppsResendKeepsADischargeGoing() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        for t in stride(from: 0.0, through: 300, by: 30) {
            _ = s.process(HelperRequest(command: .apply, state: dischargeState), now: t0 + t)
            #expect(s.watchdogTick(now: t0 + t + 15).isEmpty)
        }
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
    }

    @Test func refusedApplyIsForgottenAndWritesNothing() {
        let smc = FakeSMC.thisMac()
        let level = BatteryLevel()
        let s = make(smc, level: level)
        // A standing request that would survive the app going away ("keep limit when app is closed").
        let held = AppliedState(allowCharging: false, adapterEnabled: true, holdOnDisconnect: true)
        #expect(s.process(HelperRequest(command: .apply, state: held), now: t0).ok)
        #expect(s.requested == held)
        level.percent = 4
        let r = s.process(HelperRequest(command: .apply, state: dischargeState), now: t0)
        #expect(!r.ok)
        #expect(r.error?.contains("floor") == true)
        #expect(s.requested == .safeDefault)
        #expect(smc.writes.filter { $0.key == "CHIE" && $0.bytes != [0x00] }.isEmpty)
    }

    @Test func policyOffMeansNoWriteAndAnHonestReply() {
        let smc = FakeSMC.thisMac()
        let s = make(smc, policy: .disabled)
        let r = s.process(HelperRequest(command: .apply, state: dischargeState), now: t0)
        #expect(r.ok && r.applied?.adapterEnabled == true)
        #expect(r.refused?.isEmpty == false)
        #expect(smc.writes.isEmpty)
    }

    @Test func sleepAndTerminateSwitchTheChargerBackOn() {
        for path in ["sleep", "terminate"] {
            let smc = FakeSMC.thisMac()
            let s = make(smc)
            _ = s.process(HelperRequest(command: .apply, state: dischargeState), now: t0)
            if path == "sleep" { s.willSleep() } else { s.terminate(why: "signal 15") }
            #expect(smc.keys["CHIE"]!.bytes == [0x00], "\(path)")
        }
    }

    /// macOS keeps Energy Mode per power source (here: High Power on the charger). A change is made only
    /// for the source the app names; a request without one is refused, never run for every source.
    @Test func lowPowerModeChangesOnlyTheNamedPowerSource() {
        var got: [PowerSourceScope] = []
        let s = make(FakeSMC.thisMac(), policy: WritePolicy(lowPowerMode: true), pmset: { _, scope in got.append(scope); return 0 })
        _ = s.process(HelperRequest(command: .setLowPowerMode, lowPowerMode: true, lowPowerModeSource: .battery), now: t0)
        _ = s.process(HelperRequest(command: .setLowPowerMode, lowPowerMode: false, lowPowerModeSource: .charger), now: t0)
        let noSource = s.process(HelperRequest(command: .setLowPowerMode, lowPowerMode: false), now: t0)
        #expect(!noSource.ok && noSource.error == "Missing power source")
        #expect(got == [.battery, .charger])
        #expect(PowerSourceScope.pmsetArguments(lowPowerMode: true, scope: .battery) == ["-b", "lowpowermode", "1"])
        #expect(PowerSourceScope.pmsetArguments(lowPowerMode: false, scope: .charger) == ["-c", "lowpowermode", "0"])
        #expect(PowerSourceScope.pmsetArguments(lowPowerMode: false, scope: .battery) == ["-b", "lowpowermode", "0"])
    }

    @Test func aRequestFromAnOlderAppWithoutASourceStillDecodes() throws {
        let old = #"{"protocolVersion":1,"command":"setLowPowerMode","lowPowerMode":true}"#
        let r = try JSONDecoder().decode(HelperRequest.self, from: Data(old.utf8))
        #expect(r.lowPowerMode == true && r.lowPowerModeSource == nil)
    }

    @Test func lowPowerModeGoesOnlyThroughTheInjectedRunnerAndOnlyWhenAllowed() {
        var calls: [Bool] = []
        let off = make(FakeSMC.thisMac(), policy: .disabled, pmset: { on, _ in calls.append(on); return 0 })
        #expect(!off.process(HelperRequest(command: .setLowPowerMode, lowPowerMode: true, lowPowerModeSource: .battery), now: t0).ok)
        #expect(calls.isEmpty)
        let on = make(FakeSMC.thisMac(), policy: WritePolicy(lowPowerMode: true), pmset: { on, _ in calls.append(on); return 0 })
        let r = on.process(HelperRequest(command: .setLowPowerMode, lowPowerMode: true, lowPowerModeSource: .battery), now: t0)
        #expect(r.ok && r.policy?.lowPowerMode == true)
        #expect(calls == [true])
        let failing = make(FakeSMC.thisMac(), policy: WritePolicy(lowPowerMode: true), pmset: { _, _ in 1 })
        #expect(failing.process(HelperRequest(command: .setLowPowerMode, lowPowerMode: false, lowPowerModeSource: .charger), now: t0).error == "pmset exited 1")
    }

    @Test func secondUserCannotChangeWhatTheFirstUserHolds() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        #expect(s.process(HelperRequest(command: .apply, state: dischargeState), from: 501, now: t0).ok)
        #expect(s.holder == 501)
        // Another logged-in user's Plateau: may read, may not change.
        let other = s.process(HelperRequest(command: .apply, state: .safeDefault), from: 502, now: t0 + 5)
        #expect(!other.ok && other.error == HelperService.otherUserInControl)
        #expect(other.applied?.adapterEnabled == false)
        #expect(s.process(HelperRequest(command: .status), from: 502, now: t0 + 6).ok)
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        // The holder's own heartbeat keeps control.
        #expect(s.process(HelperRequest(command: .apply, state: dischargeState), from: 501, now: t0 + 30).ok)
    }

    /// Security audit L4: "keep the limit after quitting" with nothing held on the hardware isn't
    /// holding anything, so it doesn't lock the other user out.
    @Test func anInstructionForLaterAloneHoldsNothing() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        #expect(s.process(HelperRequest(command: .apply, state: AppliedState(holdOnDisconnect: true)), from: 501, now: t0).ok)
        #expect(s.holder == nil)
        #expect(s.process(HelperRequest(command: .apply, state: dischargeState), from: 502, now: t0 + 1).ok)
    }

    @Test func anUnidentifiedCallerCannotChangeWhatAUserHolds() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        _ = s.process(HelperRequest(command: .apply, state: dischargeState), from: 501, now: t0)
        let r = s.process(HelperRequest(command: .apply, state: .safeDefault), from: nil, now: t0 + 1)
        #expect(!r.ok && r.error == HelperService.otherUserInControl)
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
    }

    @Test func otherUsersTrafficDoesNotKeepAVanishedHolderAlive() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        _ = s.process(HelperRequest(command: .apply, state: dischargeState), from: 501, now: t0)
        for t in stride(from: 10.0, through: 90, by: 10) {
            _ = s.process(HelperRequest(command: .status), from: 502, now: t0 + t)
        }
        // 501's app went quiet: the watchdog restores the charger despite 502's requests.
        #expect(s.watchdogTick(now: t0 + 91) == [.heartbeatLost])
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        #expect(s.holder == nil)
        // Now the other user may take over.
        #expect(s.process(HelperRequest(command: .apply, state: dischargeState), from: 502, now: t0 + 110).ok)
        #expect(s.holder == 502)
    }

    @Test func anyUserMayResetAndControlIsReleasedAtDefaults() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        _ = s.process(HelperRequest(command: .apply, state: dischargeState), from: 501, now: t0)
        #expect(s.process(HelperRequest(command: .reset), from: 502, now: t0 + 1).ok)
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && s.holder == nil)
        // Back at defaults, nobody holds anything: 502 may act.
        #expect(s.process(HelperRequest(command: .apply, state: dischargeState), from: 502, now: t0 + 2).ok)
        #expect(s.process(HelperRequest(command: .apply, state: .safeDefault), from: 502, now: t0 + 3).ok)
        #expect(s.holder == nil)
        #expect(s.process(HelperRequest(command: .apply, state: dischargeState), from: 501, now: t0 + 4).ok)
    }

    @Test func aLapsedHolderIsUndoneBeforeAnotherUsersRequestIsHandled() {
        let smc = FakeSMC.thisMac()
        let s = make(smc)
        _ = s.process(HelperRequest(command: .apply, state: dischargeState), from: 501, now: t0)
        smc.writes.removeAll()
        // Before the watchdog's next run, another user's status arrives: 501's discharge is undone first.
        let r = s.process(HelperRequest(command: .status), from: 502, now: t0 + 91)
        #expect(r.applied?.adapterEnabled == true)
        #expect(smc.writes.map(\.bytes) == [[0x00]])
        #expect(s.holder == nil)
        #expect(s.watchdogTick(now: t0 + 95).isEmpty)
        #expect(s.process(HelperRequest(command: .apply, state: dischargeState), from: 502, now: t0 + 96).ok)
        #expect(s.holder == 502)
    }

    @Test func noSMCMeansEveryRequestFailsSafely() {
        let s = HelperService(controller: nil, now: t0, setLowPowerMode: { _, _ in 1 })
        #expect(!s.process(HelperRequest(command: .apply, state: dischargeState), now: t0).ok)
        #expect(s.watchdogTick(now: t0 + 500).isEmpty)
    }
}

// MARK: - Socket transport

@Suite("Helper socket: a real Unix socket in a temp directory")
struct HelperSocketTests {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("p\(UUID().uuidString.prefix(8)).sock").path

    func startServer(authorize: @escaping (uid_t?) -> Bool = { _ in true },
                     handle: @escaping (HelperRequest, uid_t?) -> HelperResponse) throws -> HelperSocketServer {
        let server = HelperSocketServer(path: path, mode: 0o600, authorize: authorize, handle: handle)
        try server.bind()
        Thread { server.serve() }.start()
        return server
    }

    @Test func roundTripReachesTheServiceAndTheFakeSMC() throws {
        let smc = FakeSMC.thisMac()
        let service = HelperService(controller: makeController(smc, policy: WritePolicy(adapterControl: true), level: BatteryLevel(), dir: tempDir()),
                                    now: Date(), setLowPowerMode: { _, _ in 1 })
        let lock = NSLock()
        let server = try startServer { req, uid in
            lock.lock(); defer { lock.unlock() }
            #expect(uid == getuid())   // the server passes on the caller's real user ID
            return service.process(req, from: uid, now: Date())
        }
        defer { server.stop() }
        let r = try HelperClient.send(HelperRequest(command: .apply, state: dischargeState), socketPath: path)
        #expect(r.ok && r.applied?.adapterEnabled == false && r.policy?.adapterControl == true)
        lock.lock(); #expect(smc.keys["CHIE"]!.bytes == [0x08]); lock.unlock()
        let back = try HelperClient.send(HelperRequest(command: .reset), socketPath: path)
        #expect(back.applied?.adapterEnabled == true)
    }

    @Test func unauthorisedCallerIsRefusedBeforeAnythingIsRead() throws {
        let calls = NSLock(), counter = Counter()
        let server = try startServer(authorize: { _ in false }) { _, _ in calls.lock(); counter.n += 1; calls.unlock(); return HelperResponse(ok: true) }
        defer { server.stop() }
        let r = try HelperClient.send(HelperRequest(command: .apply, state: dischargeState), socketPath: path)
        #expect(!r.ok && r.error == HelperError.forbidden.description)
        calls.lock(); #expect(counter.n == 0); calls.unlock()
    }

    @Test func aSilentClientDoesNotHoldUpOthers() throws {
        let server = try startServer { _, _ in HelperResponse(ok: true) }
        defer { server.stop() }
        // Connect and say nothing.
        let silent = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(silent) }
        var addr = try UnixSocket.address(path)
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(silent, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        #expect(ok == 0)
        let started = Date()
        let r = try HelperClient.send(HelperRequest(command: .status), socketPath: path, timeout: 2)
        #expect(r.ok)
        #expect(Date().timeIntervalSince(started) < 1.0)
    }

    /// Sends raw bytes and decodes the reply.
    private func rawRequest(_ body: String) throws -> HelperResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        UnixSocket.setTimeouts(fd, seconds: 2)
        var addr = try UnixSocket.address(path)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        UnixSocket.writeMessage(fd, Data(body.utf8))
        return try JSONDecoder().decode(HelperResponse.self, from: UnixSocket.readMessage(fd, limit: 65_536))
    }

    @Test func malformedRequestGetsAnErrorReply() throws {
        var handled = 0
        let server = try startServer { _, _ in handled += 1; return HelperResponse(ok: true) }
        defer { server.stop() }
        let resp = try rawRequest("{\"protocolVersion\":\(HelperIPC.protocolVersion),\"command\":\"writeAnyKey\"}")
        #expect(!resp.ok && resp.error == "Malformed request")
        #expect(handled == 0)
    }

    /// A6: the version is checked before anything else, so another version's request is named as
    /// that, even when it wouldn't decode, and is never handled.
    @Test func aRequestFromAnotherProtocolVersionIsRefusedAsSuch() throws {
        var handled = 0
        let server = try startServer { _, _ in handled += 1; return HelperResponse(ok: true) }
        defer { server.stop() }
        for body in [#"{"command":"status"}"#,                                   // an app from before the field
                     "{\"protocolVersion\":\(HelperIPC.protocolVersion + 1),\"command\":\"status\"}",
                     "{\"protocolVersion\":\(HelperIPC.protocolVersion + 1),\"command\":\"somethingNew\",\"state\":{\"x\":1}}"] {
            let resp = try rawRequest(body)
            #expect(!resp.ok && resp.error?.contains("reinstall the helper") == true, "\(body)")
            #expect(resp.protocolVersion == HelperIPC.protocolVersion)
        }
        #expect(handled == 0)
    }

    /// Architect r1 minor 3: a reset is the one request honoured from another version (it only moves
    /// back to the Mac's defaults), so an app that no longer matches can release a held pause.
    @Test func aResetFromAnotherProtocolVersionIsCarriedOut() throws {
        var got: [HelperRequest.Command] = []
        let server = try startServer { req, _ in got.append(req.command); return HelperResponse(ok: true) }
        defer { server.stop() }
        for body in [#"{"command":"reset"}"#,
                     "{\"protocolVersion\":\(HelperIPC.protocolVersion + 1),\"command\":\"reset\",\"state\":{\"newShape\":1}}"] {
            let resp = try rawRequest(body)
            #expect(resp.ok, "\(body)")
            #expect(resp.error?.contains("Its reset was carried out") == true, "the reply still names the mismatch")
        }
        #expect(got == [.reset, .reset])
        #expect(IncomingRequest.decode(Data(#"{"command":"reset"}"#.utf8)) == .resetFromOtherVersion(app: nil))
        #expect(IncomingRequest.decode(Data("{\"protocolVersion\":\(HelperIPC.protocolVersion + 1),\"command\":\"apply\"}".utf8))
                == .otherVersion(app: HelperIPC.protocolVersion + 1))
    }

    /// A6, the app's side: a helper of another version shows as that, with every write off, even
    /// when its reply wouldn't decode as this version's response.
    @Test func anotherVersionsReplyMarksTheHelperIncompatible() throws {
        let other = HelperIPC.protocolVersion + 1
        let raw = "{\"protocolVersion\":\(other),\"ok\":true,\"applied\":{\"newShape\":true}}"
        #expect(throws: HelperClient.ClientError.incompatible(other)) {
            try HelperClient.decodeReply(Data(raw.utf8), wrote: true)
        }
        var link = HelperLink()
        _ = link.absorb(HelperResponse(ok: true, policy: WritePolicy(adapterControl: true)), now: Date())
        #expect(link.connection == .connected && link.policy.adapterControl)
        link.markIncompatible(other)
        #expect(link.connection == .incompatible(other) && !link.policy.anyEnabled)
        #expect(link.stateToSend(AppliedState(adapterEnabled: false), now: Date()) == nil, "nothing is sent to it")
        var fresh = HelperLink()
        _ = fresh.absorb(HelperResponse(ok: true, policy: WritePolicy(adapterControl: true)), now: Date())
        _ = fresh.absorb(HelperResponse(ok: false, error: "SMC unavailable"), now: Date())
        #expect(fresh.connection == .connected && !fresh.policy.anyEnabled, "a reply with no policy leaves nothing enabled")
    }

    @Test func stoppedServerRemovesItsSocket() throws {
        let server = try startServer { _, _ in HelperResponse(ok: true) }
        server.stop()
        // serve() closes and unlinks on its own thread; give it a moment.
        for _ in 0..<200 where FileManager.default.fileExists(atPath: path) { usleep(10_000) }
        #expect(!HelperClient.isInstalled(socketPath: path))
        #expect(throws: HelperClient.ClientError.notInstalled) { try HelperClient.send(HelperRequest(command: .status), socketPath: path) }
    }

    @Test func writingToAVanishedPeerFailsInsteadOfKillingTheProcess() {
        var fds: [Int32] = [-1, -1]
        let made = socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)   // not inside #expect: it would get a copy of fds
        #expect(made == 0 && fds[0] > 2 && fds[1] > 2)
        guard made == 0, fds[0] > 2 else { return }
        // Set before the peer goes: macOS refuses the option afterwards (checked below).
        #expect(UnixSocket.noSigPipe(fds[0]))
        close(fds[1])
        // Without SO_NOSIGPIPE this write would raise SIGPIPE and end the test run.
        #expect(!UnixSocket.writeMessage(fds[0], Data("x".utf8)))
        close(fds[0])
    }

    @Test func protectionCannotBeAddedAfterThePeerHungUp() {
        var fds: [Int32] = [-1, -1]
        let made = socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        guard made == 0, fds[0] > 2 else { Issue.record("socketpair failed"); return }
        close(fds[1])
        // The server relies on this result to drop such a caller without writing to it.
        #expect(!UnixSocket.noSigPipe(fds[0]))
        close(fds[0])
    }

    @Test func noUserIDMeansNoAccess() {
        #expect(!PeerAuth.isAuthorized(nil))
        #expect(PeerAuth.isAuthorized(uid_t(0)))
        #expect(!PeerAuth.isAuthorized(uid: 4_294_967_294))   // nobody (-2)
    }

    @Test func overlongPathIsRefusedNotTruncated() {
        #expect(throws: UnixSocket.Failure.self) { try UnixSocket.address("/tmp/" + String(repeating: "a", count: 200)) }
        #expect(throws: UnixSocket.Failure.self) { try UnixSocket.address("") }
    }
}

final class Counter { var n = 0 }

// MARK: - AppModel ↔ helper, end to end

/// A Mac in memory: fake SMC, the helper's real decision code, a clock, and a battery that reports
/// "unplugged" while CHIE holds the charger off.
@MainActor
final class FakeMac {
    let smc = FakeSMC.thisMac()
    let level = BatteryLevel()
    var cablePluggedIn = true
    /// Whether the battery reports charging (only while the charger is connected and on).
    var charging = false
    /// Battery current: negative while the battery helps power the Mac.
    var amperageMA = 0
    /// macOS's time to 100% while plugged in.
    var minutesToFull: Int? = nil
    var temperatureC: Double? = nil
    /// The charger's rating and the Mac's draw, for the weak-charger rule (nil: not reported).
    var adapterWatts: Double? = nil
    /// Architect #11: how long a reply takes to reach the app (0: at once, as before). The helper acts
    /// when the request arrives; the app hears `replyDelay` later. Past the real client's 2 s socket
    /// timeout the app gets a timeout error instead, though the helper has already acted.
    var replyDelay: TimeInterval = 0
    static let clientTimeout: TimeInterval = 2
    /// Replies on their way, in the order sent (the real client's queue is serial).
    private var inTransit: [(due: Date, deliver: () -> Void)] = []
    /// Replies the app has received.
    private(set) var delivered = 0
    var systemPowerW: Double? = nil
    /// What the charger delivers (SMC), read only while it's connected and switched on.
    var adapterInputW: Double? = nil
    /// Some Macs keep saying "plugged in" with the charger switched off (Mac16,7 doesn't).
    var reportsPluggedWhileChargerOff = false
    var now = t0
    var installed = true
    /// While true, every send fails as if the helper weren't answering.
    var helperDown = false
    /// A helper of another protocol version: it carries out only a reset (as the real one does, through
    /// `IncomingRequest`), and every reply reads as a version mismatch.
    var helperProtocol: Int?
    var sent: [HelperRequest.Command] = []
    /// Low Power Mode per source, as macOS keeps it, changed only through the helper's pmset runner.
    var lowPower: [PowerSourceScope: Bool] = [.battery: false, .charger: false]
    /// Each pmset change, in order.
    var pmsetCalls: [LowPowerChange] = []
    var watchdogActions: [HelperService.WatchdogAction] = []
    /// What the fake helper answers to the five setup requests (nil: a helper without setup checks).
    var setupStatus: SetupStatus?
    /// Every setup request the app sent, in order.
    var setupRequests: [HelperRequest] = []
    let service: HelperService
    private var lastWatchdog = t0

    /// What the fake powermetrics prints (protocol 3), and how many times it ran.
    var powerMetricsOutput: Result<Data, Error> = .failure(HelperError.unsupported("no powermetrics in this test"))
    var powerMetricsRuns = 0
    /// Energy Mode per source as the fake pmset keeps it, and each change made (protocol 3).
    var energyMode: [PowerSourceScope: EnergyMode] = [.battery: .automatic, .charger: .high]
    var energyModeCalls: [EnergyModeChange] = []
    /// The fake pmset's exit status for powermode (0: done; anything else: failed, nothing changed).
    var energyModeExitStatus: Int32 = 0

    /// `unreadableAtStart`: SMC keys that can't be read while the helper starts (and probes).
    init(policy: WritePolicy = WritePolicy(adapterControl: true), macOSLimit: MacOSLimitAccess? = nil,
         unreadableAtStart: Set<String> = []) {
        smc.unreadableKeys = unreadableAtStart
        let box = PmsetBox()
        let power = PowerBox()
        let energy = EnergyBox()
        service = HelperService(controller: makeController(smc, policy: policy, level: level, dir: tempDir(), macOSLimit: macOSLimit),
                                now: t0, setLowPowerMode: { on, scope in box.run?(on, scope) ?? 1 },
                                runPowerMetrics: { done in power.run?(done) },
                                setEnergyMode: { mode, scope in energy.run?(mode, scope) ?? 1 })
        energy.run = { [unowned self] mode, scope in
            guard policy.powerMode else { Issue.record("pmset powermode must not run"); return 1 }
            energyModeCalls.append(EnergyModeChange(mode, scope))
            guard energyModeExitStatus == 0 else { return energyModeExitStatus }
            energyMode[scope] = mode
            return 0
        }
        power.run = { [unowned self] done in
            guard policy.powerMetrics else { Issue.record("powermetrics must not run"); return }
            powerMetricsRuns += 1
            done(powerMetricsOutput)
        }
        box.run = { [unowned self] on, scope in
            guard policy.lowPowerMode else { Issue.record("pmset must not run"); return 1 }
            pmsetCalls.append(LowPowerChange(on, scope)); lowPower[scope] = on
            return 0
        }
        (macOSLimit as? FakeMacOSLimit)?.onCharger = { [unowned self] in cablePluggedIn && !chargerOff }
    }

    var chargerOff: Bool { smc.keys["CHIE"]!.bytes != [0x00] }

    var hooks: AppHooks {
        AppHooks(probe: HardwareProber.probe(smc: smc),
                 readBattery: { [unowned self] at in
                     BatterySnapshot(timestamp: at, percent: level.percent ?? 0,
                                     isPluggedIn: cablePluggedIn && !chargerOff, isCharging: charging && cablePluggedIn && !chargerOff,
                                     amperageMA: amperageMA, temperatureC: temperatureC,
                                     adapterRatedWatts: cablePluggedIn && (!chargerOff || reportsPluggedWhileChargerOff) ? adapterWatts : nil,
                                     systemPowerW: systemPowerW, adapterInputW: cablePluggedIn && !chargerOff ? adapterInputW : nil,
                                     minutesToFull: minutesToFull,
                                     lowPowerMode: lowPower[cablePluggedIn && !chargerOff ? .charger : .battery] ?? false) },
                 helperInstalled: { [unowned self] in installed },
                 sendToHelper: { [unowned self] req, done in
                     sent.append(req.command)
                     if helperDown { done(.failure(HelperClient.ClientError.connectFailed(ECONNREFUSED))); return }
                     if let other = helperProtocol {
                         if req.command == .reset { _ = service.process(HelperRequest(command: .reset), now: now) }
                         done(.failure(HelperClient.ClientError.incompatible(other))); return
                     }
                     var reply: HelperResponse
                     switch req.command {
                     case .runCheck, .stopCheck, .checkStatus, .switchOff:
                         setupRequests.append(req)
                         reply = HelperResponse(ok: setupStatus != nil, error: setupStatus == nil ? HelperService.setupUnavailable : nil)
                         reply.setup = setupStatus
                     default:
                         reply = service.process(req, now: now)
                     }
                     guard replyDelay > 0 else { delivered += 1; done(.success(reply)); return }
                     let late = replyDelay > Self.clientTimeout
                     inTransit.append((due: now + min(replyDelay, Self.clientTimeout), deliver: { [unowned self] in
                         delivered += 1
                         done(late ? .failure(HelperClient.ClientError.io("timed out")) : .success(reply))
                     }))
                 },
                 now: { [unowned self] in now })
    }

    /// Advances the clock, running the daemon's 15 s watchdog on schedule and the app's tick.
    func run(_ seconds: TimeInterval, every step: TimeInterval = 5, model: AppModel, check: (() -> Void)? = nil) {
        let end = now + seconds
        while now < end {
            now += step
            while now.timeIntervalSince(lastWatchdog) >= 15 {
                lastWatchdog += 15
                watchdogActions += service.watchdogTick(now: lastWatchdog)
            }
            deliverDueReplies()
            model.tick()
            check?()
        }
    }
}

extension FakeMac {
    /// Hands the app every reply whose time has come, oldest first.
    func deliverDueReplies() {
        while let first = inTransit.first, first.due <= now {
            inTransit.removeFirst()
            first.deliver()
        }
    }
    var repliesInTransit: Int { inTransit.count }
}

/// Lets the fake's pmset runner refer to the fake, which owns the service it is handed to.
final class PmsetBox { var run: ((Bool, PowerSourceScope) -> Int32)? }
final class EnergyBox { var run: ((EnergyMode, PowerSourceScope) -> Int32)? }
final class PowerBox { var run: ((@escaping (Result<Data, Error>) -> Void) -> Void)? }

@Suite("App ↔ helper wiring, end to end")
@MainActor
struct AppHelperWiringTests {
    func start(_ mac: FakeMac) -> AppModel {
        let model = AppModel(launchMode: .normal, persist: false, hooks: mac.hooks)
        model.start()
        return model
    }

    /// E1/E13: the low-battery rule's battery setting is put back at the next plug-in, through the
    /// helper, battery first, and the charger's own setting is only touched by the charger rule.
    @Test func lowPowerRulesReachTheHelperForTheRightSource() async {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, lowPowerMode: true))
        mac.cablePluggedIn = false
        mac.level.percent = 25
        let model = start(mac)
        var r = LowPowerRules(); r.enabled = true; r.onCharger = .leave; r.onBattery = .leave; r.lowPercent = 20
        model.lowPowerRules = r
        mac.run(10, model: model)
        #expect(mac.pmsetCalls.isEmpty, "the first reading only records")
        mac.level.percent = 20
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.pmsetCalls == [LowPowerChange(true, .battery)])
        mac.cablePluggedIn = true
        mac.run(10, model: model)
        await drainMain()
        #expect(mac.pmsetCalls == [LowPowerChange(true, .battery), LowPowerChange(false, .battery)])
        #expect(mac.lowPower == [.battery: false, .charger: false])
        // A hand toggle goes to the source in use, as macOS reports it.
        model.setLowPowerMode(true)
        #expect(mac.pmsetCalls.last == LowPowerChange(true, .charger))
        // While Plateau holds the charger off, macOS runs on battery: a hand toggle is the battery's.
        mac.level.percent = 60
        mac.run(10, model: model)
        model.startDischarge(to: 40)
        #expect(mac.chargerOff && model.effectivelyPluggedIn)
        mac.run(5, model: model)
        model.setLowPowerMode(false)
        #expect(mac.pmsetCalls.last == LowPowerChange(false, .battery))
    }

    @Test func aLowPowerChangeTheHelperCantMakeIsReported() {
        let mac = FakeMac(policy: WritePolicy(adapterControl: true, lowPowerMode: true))
        let model = start(mac)
        mac.helperDown = true
        model.setLowPowerMode(true)
        #expect(model.lastActionMessage?.hasPrefix("Low Power Mode wasn't changed") == true)
    }

    @Test func macOSsLimitIsReadAtMostOnceAMinuteAndShown() {
        let mac = FakeMac()
        var reads = 0
        var hooks = mac.hooks
        hooks.readSystemLimit = { reads += 1; return SystemChargeLimit.parse(battlimitTwoEntries) }
        let model = AppModel(launchMode: .normal, persist: false, hooks: hooks)
        model.start()
        #expect(reads == 1)
        #expect(model.macOSLimit == 80)
        #expect(model.feature("Charge limit")?.state == .byMacOS)
        mac.run(55, model: model)
        #expect(reads == 1, "not re-read within a minute")
        mac.run(10, model: model)
        #expect(reads == 2)
        model.simulation = true
        #expect(model.macOSLimit == nil, "the simulator never shows the real Mac's limit")
    }

    @Test func dischargeRunsWhileMacOSSaysUnpluggedThenStopsAtTarget() {
        let mac = FakeMac()
        let model = start(mac)
        #expect(model.helper == .connected && model.policy.adapterControl)
        model.startDischarge(to: 77)
        #expect(mac.chargerOff)
        mac.run(60, model: model) {
            #expect(model.controller.manualDischargeTarget == 77)
            #expect(model.chargerHeldOff && model.effectivelyPluggedIn)
        }
        #expect(mac.chargerOff)
        mac.level.percent = 77
        mac.run(5, model: model)
        #expect(!mac.chargerOff)
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(mac.watchdogActions.isEmpty)
    }

    @Test func heartbeatKeepsTheHelperFromStepping_inAtTheSlowestTickRate() {
        for step in [2.0, 5.0, 20.0] {
            let mac = FakeMac()
            let model = start(mac)
            model.startDischarge(to: 50)
            mac.run(600, every: step, model: model)
            #expect(mac.watchdogActions.isEmpty, "tick every \(step) s")
            #expect(mac.chargerOff, "tick every \(step) s")
        }
    }

    @Test func oneDroppedReplyDoesNotCancelTheDischarge() {
        let mac = FakeMac()
        let model = start(mac)
        model.startDischarge(to: 77)
        mac.run(25, model: model)
        mac.helperDown = true
        mac.run(15, model: model)               // the heartbeat and a status check fail
        #expect(model.helper != .connected)
        #expect(model.controller.manualDischargeTarget == 77)
        mac.helperDown = false
        mac.run(40, model: model)               // next status check reconnects
        #expect(model.helper == .connected)
        #expect(model.controller.manualDischargeTarget == 77)
        #expect(mac.chargerOff && mac.watchdogActions.isEmpty)
    }

    @Test func aHelperDownForMinutesIsAskedAtMostEveryFiveSeconds() {
        let mac = FakeMac()
        let model = start(mac)
        mac.helperDown = true
        mac.run(5, every: 1, model: model)          // the first failure
        let before = mac.sent.count
        mac.run(300, every: 1, model: model)        // ticks every second for five minutes
        // Every request counts: while the link is in error the retry is an apply (the wanted state),
        // not a status poll (HelperLink.pollRequest), but still one per 5 s slot. Past the helper's
        // 90 s watchdog with no reply, only status polls (engineer r2 MAJOR).
        let polls = mac.sent.count - before
        #expect(polls <= 61 && polls >= 55, "\(polls) requests in 300 s")
        let sent = Array(mac.sent.suffix(polls))
        #expect(sent.prefix(10).allSatisfy { $0 == .apply }, "within the watchdog's time each retry carries the wanted state")
        #expect(sent.suffix(30).allSatisfy { $0 == .status }, "past it, nothing keeps the helper from restoring the defaults")
        #expect(model.helper != .connected)
    }

    /// At a 20 s update interval, one failed request at any point in the cycle is made up before the
    /// helper's 90 s heartbeat timeout: the charger is never switched back on mid-discharge.
    /// The fake answers inline, so the apply goes out in the same tick as the status poll; the real app
    /// waits a tick for the reply, which is where the old 30 s poll could pass 90 s. This test guards
    /// the outcome; `afterAFailureTheStatusIsAskedForAtOnce` pins the rule (it fails without it, this doesn't).
    @Test func oneFailureAtATwentySecondIntervalNeverReachesTheWatchdog() {
        for failing in 1...6 {
            let mac = FakeMac()
            let model = start(mac)
            mac.level.percent = 95
            model.startDischarge(to: 60)
            var tick = 0
            mac.run(240, every: 20, model: model) {
                tick += 1
                mac.helperDown = tick == failing + 2   // down for exactly one tick, then back
            }
            #expect(mac.watchdogActions.allSatisfy { $0 != .heartbeatLost }, "failure at tick \(failing + 2)")
            #expect(mac.chargerOff, "failure at tick \(failing + 2)")
            #expect(model.helper == .connected)
        }
    }

    @Test func helperSilentPastTheWatchdogEndsInTheChargerOn() {
        let mac = FakeMac()
        let model = start(mac)
        model.startDischarge(to: 77)
        mac.helperDown = true
        mac.run(120, model: model)
        #expect(mac.watchdogActions == [.heartbeatLost])
        #expect(!mac.chargerOff)
        #expect(!model.chargerHeldOff)
    }

    @Test func sleepPausesTheDischargeAndWakeResumesIt() {
        let mac = FakeMac()
        let model = start(mac)
        model.startDischarge(to: 77)
        mac.run(10, model: model)
        #expect(mac.chargerOff)
        model.systemWillSleep()
        mac.service.willSleep()
        #expect(!mac.chargerOff)
        #expect(model.controller.manualDischargeTarget == 77)   // paused, not cancelled
        mac.now += 3600
        model.systemDidWake()
        #expect(model.controller.manualDischargeTarget == 77)
        #expect(mac.chargerOff)                                 // resumed after wake
    }

    /// Seen on this Mac (2026-12-21, lid closed): macOS woke it for maintenance (DarkWake) several times
    /// without a "powered on" message, and slept again without a new "will sleep", so the helper's sleep
    /// latch timed out after 300 s while the Mac was still lid-closed. The app's requests during those
    /// half-wakes must still ask for the charger on: it hasn't had "did wake" (sent only on full wake).
    @Test func maintenanceWakesKeepTheChargerOnAfterTheHelpersLatchTimesOut() {
        let mac = FakeMac()
        let model = start(mac)
        model.startDischarge(to: 77)
        mac.run(10, model: model)
        #expect(mac.chargerOff)
        model.systemWillSleep()
        mac.service.systemWillSleep(now: mac.now)
        #expect(!mac.chargerOff)
        var offDuringHalfWakes = 0
        for _ in 0..<3 {                                  // asleep, then a half-wake with the app's timers running
            mac.now += 240
            mac.run(60, model: model) { if mac.chargerOff { offDuringHalfWakes += 1 } }
        }
        #expect(mac.service.sleepingSince == nil, "the helper's latch has timed out, as on the real Mac")
        #expect(offDuringHalfWakes == 0, "the charger was off in \(offDuringHalfWakes) half-wake ticks")
        #expect(model.controller.manualDischargeTarget == 77, "paused for sleep, not cancelled")
        model.systemDidWake()
        mac.service.systemHasPoweredOn()
        mac.run(10, model: model)
        #expect(mac.chargerOff, "resumed at the full wake")
    }

    /// Seen on 2026-12-21: stepping the limit 85, 90, 95, 90, 85 within a minute logged only the first
    /// three, so the log ended at 95% while macOS held 85%. Every change is logged, in order.
    @Test func everyMacOSLimitChangeIsLoggedInOrder() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let logs = LogBox()
        let service = HelperService(controller: makeController(FakeSMC.thisMac(), policy: WritePolicy(macOSChargeLimit: true),
                                                               level: BatteryLevel(), dir: tempDir(), macOSLimit: prefs),
                                    now: t0, setLowPowerMode: { _, _ in 1 }, log: { logs.lines.append($0) })
        var now = t0
        for v in [85, 90, 95, 90, 85] {
            now += 10
            #expect(service.process(HelperRequest(command: .setMacOSLimit, macOSLimit: v), now: now).ok)
        }
        #expect(prefs.values.limit == 85)
        let set = logs.lines.filter { $0.hasPrefix("macOS charge limit set to") }
        #expect(set == [85, 90, 95, 90, 85].map { "macOS charge limit set to \($0)%" }, "\(set)")
    }

    /// Seen on 2026-12-21: 85% and back to the original 80% left "outstanding changes: macoslimit".
    @Test func settingTheOriginalLimitAgainClearsTheRecord() {
        let prefs = FakeMacOSLimit(state: 1, limit: 80)
        let ctl = makeController(FakeSMC.thisMac(), policy: WritePolicy(macOSChargeLimit: true),
                                 level: BatteryLevel(), dir: tempDir(), macOSLimit: prefs)
        try? ctl.setMacOSLimit(85)
        #expect(ctl.outstandingChanges == ["macoslimit"])
        try? ctl.setMacOSLimit(80)
        #expect(prefs.values.limit == 80)
        #expect(ctl.outstandingChanges.isEmpty, "\(ctl.outstandingChanges)")
        #expect(!ctl.macOSLimitChanged)
    }

    @Test func quittingSwitchesTheChargerBackOn() {
        let mac = FakeMac()
        let model = start(mac)
        model.startDischarge(to: 77)
        #expect(mac.chargerOff)
        model.shutdown()
        #expect(!mac.chargerOff)
    }

    @Test func switchingToTheSimulatorHandsTheHardwareBack() {
        let mac = FakeMac()
        let model = start(mac)
        model.startDischarge(to: 77)
        #expect(mac.chargerOff)
        model.simulation = true
        #expect(!mac.chargerOff)
        #expect(mac.sent.last == .reset)
    }

    @Test func policyOffMeansNothingIsWrittenAndTheUISaysSo() {
        let mac = FakeMac(policy: .disabled)
        let model = start(mac)
        // Architect #9: the command itself refuses, so nothing is even asked of the helper.
        #expect(model.startDischarge(to: 77) == "Off until the charger control has been checked on this Mac")
        mac.run(30, model: model)
        #expect(mac.smc.writes.isEmpty)
        #expect(!model.chargerHeldOff && !model.isEnforced)
        #expect(model.controller.manualDischargeTarget == nil)
    }

    @Test func noHelperMeansNoTrafficAndAPlainNotice() {
        let mac = FakeMac()
        mac.installed = false
        let model = start(mac)
        #expect(model.startDischarge(to: 77)?.contains("helper") == true, "the refusal names the helper")
        mac.run(60, model: model)
        #expect(mac.sent.isEmpty && mac.smc.writes.isEmpty)
        #expect(model.helper == .notInstalled)
    }

    @Test func aRealUnplugAfterTheConfirmationExpiresEndsTheDischarge() {
        let mac = FakeMac()
        let model = start(mac)
        model.startDischarge(to: 77)
        mac.helperDown = true
        mac.cablePluggedIn = false
        mac.run(120, model: model)
        #expect(model.controller.manualDischargeTarget == nil)
        #expect(!mac.chargerOff)
    }
}

/// Runs work the model queued on the main queue (rule-driven changes are sent on the next turn).
/// Suspending lets the main queue run them: a test running on it can't spin the run loop for that.
@MainActor func drainMain() async { try? await Task.sleep(nanoseconds: 50_000_000) }
