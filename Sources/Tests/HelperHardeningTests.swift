import Foundation
import Testing

// The 2026-12-18 audit of the root helper, before its first install: recovery that retries, refusals
// that keep the charger on, exit codes the scripts rely on, and how the root-owned files are opened.
// Everything runs on a fake SMC in a temporary folder.

private let h0 = Date(timeIntervalSince1970: 1_800_000_000)
private let offState = AppliedState(allowCharging: true, adapterEnabled: false)

private func hardeningDir() -> String {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-hard-\(UUID().uuidString)").path
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}

private func controller(_ smc: FakeSMC, dir: String, requireRoot: Bool = false,
                        policy: WritePolicy = WritePolicy(adapterControl: true)) -> SMCController {
    SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: policy, policyNote: "test",
                  store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: requireRoot),
                  batteryPercent: { 80 })
}

/// A CHIE write of "on" (00) that fails `times` times, then works.
private func failingSwitchOn(_ smc: FakeSMC, times: Int) {
    var left = times
    smc.failWrite = { key, bytes in
        guard key == "CHIE", bytes == [0x00], left > 0 else { return false }
        left -= 1
        return true
    }
}

@Suite("Helper hardening: recovery retries")
struct HelperRecoveryRetryTests {
    func service(_ smc: FakeSMC, dir: String = hardeningDir(), pauses: Box<[TimeInterval]>) -> HelperService {
        HelperService(controller: controller(smc, dir: dir), now: h0, pause: { pauses.value.append($0) })
    }

    @Test func shutdownRetriesUntilTheChargerIsBackOn() {
        let smc = FakeSMC.thisMac(), pauses = Box<[TimeInterval]>([])
        let s = service(smc, pauses: pauses)
        _ = s.process(HelperRequest(command: .apply, state: offState), now: h0)
        #expect(smc.keys["CHIE"]!.bytes == [0x08])
        failingSwitchOn(smc, times: 3)
        #expect(s.terminate(why: "signal 15"))
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        #expect(pauses.value == [0.5, 0.5, 0.5], "three failures, three waits, then success")
    }

    @Test func shutdownGivesUpAfterItsBudgetAndSaysSo() {
        let smc = FakeSMC.thisMac(), pauses = Box<[TimeInterval]>([]), logged = Box<[String]>([])
        let s = HelperService(controller: controller(smc, dir: hardeningDir()), now: h0, log: { logged.value.append($0) }, pause: { pauses.value.append($0) })
        _ = s.process(HelperRequest(command: .apply, state: offState), now: h0)
        failingSwitchOn(smc, times: 1_000)
        #expect(!s.terminate(why: "signal 15"), "the daemon exits non-zero")
        #expect(logged.value.contains { $0.hasPrefix("ERROR: still recorded as changed after 10 tries: adapter") })
        #expect(pauses.value.count == HelperService.terminateRetries - 1)
        #expect(pauses.value.reduce(0, +) < 10, "well inside launchd's exit timeout")
    }

    @Test func sleepRetriesUntilTheChargerIsBackOn() {
        let smc = FakeSMC.thisMac(), pauses = Box<[TimeInterval]>([]), logged = Box<[String]>([])
        let s = HelperService(controller: controller(smc, dir: hardeningDir()), now: h0, log: { logged.value.append($0) }, pause: { pauses.value.append($0) })
        _ = s.process(HelperRequest(command: .apply, state: offState), now: h0)
        failingSwitchOn(smc, times: 2)
        #expect(s.willSleep())
        #expect(logged.value == ["before sleep: charger switched back on"])
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
        #expect(pauses.value.count == 2)
    }

    @Test func sleepGivesUpWithinAboutTwoSeconds() {
        let smc = FakeSMC.thisMac(), pauses = Box<[TimeInterval]>([])
        let s = service(smc, pauses: pauses)
        _ = s.process(HelperRequest(command: .apply, state: offState), now: h0)
        failingSwitchOn(smc, times: 1_000)
        #expect(!s.willSleep())
        #expect(pauses.value.reduce(0, +) <= 2)
    }

    @Test func nothingToRestoreMeansNoRetries() {
        let smc = FakeSMC.thisMac(), pauses = Box<[TimeInterval]>([])
        let s = service(smc, pauses: pauses)
        #expect(s.terminate(why: "signal 15") && s.willSleep())
        #expect(pauses.value.isEmpty && smc.writes.isEmpty)
    }
}

@Suite("Helper hardening: refusals that keep the charger on")
struct HelperRefusalTests {
    @Test func noSleepNotificationsMeansNoSwitchOff() {
        let smc = FakeSMC.thisMac()
        let s = HelperService(controller: controller(smc, dir: hardeningDir()), now: h0)
        s.sleepGuardAvailable = false
        let r = s.process(HelperRequest(command: .apply, state: offState), now: h0)
        #expect(r.ok && r.applied?.adapterEnabled == true)
        #expect(r.refused?.contains { $0.contains("no sleep notifications") } == true)
        #expect(smc.writes.isEmpty)
    }
}

@Suite("Helper hardening: unrecorded changes and exit codes")
struct HelperReportingTests {
    @Test func aChangedChargerWithNoRecordIsReportedNotTouched() {
        let smc = FakeSMC.thisMac()
        smc.keys["CHIE"]!.bytes = [0x08]
        let dir = hardeningDir()
        let ctl = controller(smc, dir: dir)
        #expect(ctl.unrecordedChanges().count == 1)
        #expect(ctl.unrecordedChanges().first?.hasPrefix("CHIE reads 08, not its default 00") == true)
        var logged: [String] = []
        let s = HelperService(controller: ctl, now: h0, log: { logged.append($0) })
        s.start()
        #expect(smc.writes.isEmpty, "start-up writes only what the record lists")
        #expect(logged.contains { $0.hasPrefix("WARNING: CHIE reads 08") })
    }

    @Test func aRecordedChangeIsNotReportedAsUnrecorded() throws {
        let smc = FakeSMC.thisMac()
        let ctl = controller(smc, dir: hardeningDir())
        _ = try ctl.apply(offState)
        #expect(ctl.unrecordedChanges().isEmpty)
        smc.keys["CHIE"]!.bytes = [0x00]
        #expect(ctl.unrecordedChanges().isEmpty)
    }

    @Test func resetExitCodes() {
        #expect(HelperExit.reset(outstanding: []) == 0)
        #expect(HelperExit.reset(outstanding: ["macoslimit"]) == 3)
        #expect(HelperExit.reset(outstanding: ["adapter"]) == 1)
        #expect(HelperExit.reset(outstanding: ["adapter", "macoslimit"]) == 1)
        #expect(HelperExit.reset(outstanding: [], unrecorded: true) == 4, "uninstall stops on a key off with no record")
        #expect(HelperExit.reset(outstanding: ["adapter"], unrecorded: true) == 1)
        #expect(HelperExit.reset(outstanding: ["macoslimit"], unrecorded: true) == 4, "a leftover limit must not hide a charger that reads off")
    }
}

@Suite("Helper hardening: from the independent review")
struct HelperReviewFixTests {
    /// A switch-on whose write reports an error while the key already reads "on" clears the record;
    /// otherwise --reset and uninstall would fail forever.
    @Test func aFailingSwitchOnThatAlreadyReadsOnClearsTheRecord() throws {
        let smc = FakeSMC.thisMac()
        let dir = hardeningDir()
        try HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false).save(HelperState(dirty: ["adapter"]))
        smc.failWrite = { key, _ in key == "CHIE" }
        let ctl = controller(smc, dir: dir)
        ctl.rollBack(why: "manual --reset")
        #expect(!ctl.hasOutstandingChanges)
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
    }

    @Test func aFailingSwitchOnThatStillReadsOffStaysRecorded() throws {
        let smc = FakeSMC.thisMac()
        smc.keys["CHIE"]!.bytes = [0x08]
        let dir = hardeningDir()
        try HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false).save(HelperState(dirty: ["adapter"]))
        smc.failWrite = { key, _ in key == "CHIE" }
        let ctl = controller(smc, dir: dir)
        ctl.rollBack(why: "manual --reset")
        #expect(ctl.outstandingChanges == ["adapter"])
    }

    /// --reset in another process cleared the record after the daemon recorded its switch-off; the
    /// daemon's own rollback (SIGTERM, heartbeat, the app's reset) still switches the charger on.
    @Test func aRecordClearedElsewhereDoesntHideASwitchOffThisProcessMade() throws {
        let smc = FakeSMC.thisMac()
        let dir = hardeningDir()
        let daemon = controller(smc, dir: dir)
        _ = try daemon.apply(offState)
        let other = controller(smc, dir: dir)
        smc.failWrite = { _, _ in true }          // the other process's restore doesn't take
        other.rollBack(why: "manual --reset")
        try HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false).save(HelperState())
        smc.failWrite = { _, _ in false }
        #expect(smc.keys["CHIE"]!.bytes == [0x08] && !daemon.hasOutstandingChanges)
        daemon.rollBack(why: "signal 15")
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
    }

    /// The same, when the daemon's first restore fails too: it keeps counting the charger as off, so
    /// shutdown doesn't report success and the next try still switches it on.
    @Test func aFailedRestoreOfAnUnrecordedSwitchOffIsRetried() throws {
        let smc = FakeSMC.thisMac()
        let dir = hardeningDir()
        let daemon = controller(smc, dir: dir)
        _ = try daemon.apply(offState)
        try HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false).save(HelperState())
        smc.failWrite = { _, _ in true }
        daemon.rollBack(why: "signal 15")
        #expect(!daemon.current.adapterEnabled && !daemon.chargingAtDefaults, "not reported as done")
        smc.failWrite = { _, _ in false }
        #expect(daemon.prepareForSleep())
        #expect(smc.keys["CHIE"]!.bytes == [0x00])
    }

    /// A key that only looked absent (an SMC error during the probe) keeps its record.
    @Test func aRecordIsClearedOnlyForAKeyTheSMCSaysIsMissing() throws {
        let smc = FakeSMC.thisMac()
        let dir = hardeningDir()
        try HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false).save(HelperState(dirty: ["adapter"]))
        var probe = HardwareProber.probe(smc: smc)
        probe.adapterControl = nil                // as if the probe's read had failed
        let ctl = SMCController(smc: smc, probe: probe, policy: WritePolicy(adapterControl: true), policyNote: "test",
                                store: HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false),
                                batteryPercent: { 80 })
        smc.unreadableKeys = ["CHIE"]             // still can't be read at rollback time
        ctl.rollBack(why: "startup")
        #expect(ctl.outstandingChanges == ["adapter"], "CHIE exists, so the record stays for the next try")
        smc.unreadableKeys = []
        smc.keys["CHIE"] = nil                    // now truly missing
        ctl.rollBack(why: "startup")
        #expect(!ctl.hasOutstandingChanges)
    }

    @Test func theServiceLockTellsBusyFromBroken() {
        let path = hardeningDir() + "/helper-running.lock"
        guard case .held(let fd) = ServiceLock.attempt(path: path) else { Issue.record("not held"); return }
        #expect(ServiceLock.attempt(path: path) == .busy)
        ServiceLock.release(fd)
        let link = hardeningDir() + "/link.lock"
        try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        guard case .unavailable = ServiceLock.attempt(path: link) else { Issue.record("a link must not count as busy"); return }
    }
}

@Suite("Helper hardening: root-owned files")
struct HelperFileTests {
    @Test func aSymlinkedPolicyIsIgnored() throws {
        let dir = hardeningDir()
        let real = dir + "/elsewhere.json"
        try Data(#"{"adapterControl": true}"#.utf8).write(to: URL(fileURLWithPath: real))
        try FileManager.default.createSymbolicLink(atPath: dir + "/helper-policy.json", withDestinationPath: real)
        let (p, note) = PolicyLoader.load(path: dir + "/helper-policy.json", folderMustBeRoot: false)
        #expect(p == .disabled)
        #expect(note == "Policy file is a symbolic link: ignored, writes disabled.")
    }

    @Test func aPolicyInAFolderOthersControlIsIgnored() throws {
        let dir = hardeningDir()
        try Data(#"{"adapterControl": true}"#.utf8).write(to: URL(fileURLWithPath: dir + "/helper-policy.json"))
        let (p, note) = PolicyLoader.load(path: dir + "/helper-policy.json")
        #expect(p == .disabled && note.hasPrefix("Policy folder isn't root-owned"))
        let (_, missing) = PolicyLoader.load(path: dir + "/none.json")
        #expect(missing == "No policy file: all hardware writes disabled.")
    }

    @Test func aSymlinkedRecordCountsAsUnreadableSoTheChargerIsRestored() throws {
        let dir = hardeningDir()
        let real = dir + "/other.json"
        try JSONEncoder().encode(HelperState()).write(to: URL(fileURLWithPath: real))
        try FileManager.default.createSymbolicLink(atPath: dir + "/helper-state.json", withDestinationPath: real)
        let r = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false).read()
        #expect(r.unreadable && r.state.dirty.contains("adapter"))
        let smc = FakeSMC.thisMac()
        smc.keys["CHIE"]!.bytes = [0x08]
        controller(smc, dir: dir).rollBack(why: "startup")
        #expect(smc.keys["CHIE"]!.bytes == [0x00], "assumed changed, so the charger is switched on")
    }

    @Test func savingReplacesALinkInsteadOfWritingThroughIt() throws {
        let dir = hardeningDir()
        let target = dir + "/target.txt"
        try Data("untouched".utf8).write(to: URL(fileURLWithPath: target))
        try FileManager.default.createSymbolicLink(atPath: dir + "/helper-state.json", withDestinationPath: target)
        let store = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
        try store.save(HelperState(dirty: ["adapter"]))
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "untouched")
        let attrs = try FileManager.default.attributesOfItem(atPath: dir + "/helper-state.json")
        #expect(attrs[.type] as? FileAttributeType == .typeRegular)
        #expect((attrs[.posixPermissions] as? Int) == 0o644)
        #expect(store.read().state.dirty == ["adapter"])
    }

    @Test func inAFolderOthersControlANewChangeIsRefusedButClearingWorks() throws {
        let dir = hardeningDir()
        let store = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: true)
        #expect(throws: HelperError.self) { try store.update { $0.dirty.insert("adapter") } }
        try HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false).save(HelperState(dirty: ["adapter"]))
        try store.update { $0.dirty.remove("adapter") }
        #expect(store.read().state.dirty.isEmpty, "reset and uninstall can always finish")
        // And no switch-off without a record: the write never happens.
        let smc = FakeSMC.thisMac()
        let ctl = SMCController(smc: smc, probe: HardwareProber.probe(smc: smc), policy: WritePolicy(adapterControl: true),
                                policyNote: "test", store: store, batteryPercent: { 80 })
        #expect(throws: HelperError.self) { try ctl.apply(offState) }
        #expect(smc.keys["CHIE"]!.bytes == [0x00] && smc.writes.isEmpty)
    }
}

/// A mutable value the closures above can share.
final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

@Suite("Helper hardening: the socket")
struct HelperSocketHardeningTests {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("q\(UUID().uuidString.prefix(8)).sock").path

    private func connectIdle() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = UnixSocket.noSigPipe(fd)   // writing to a connection the server closed must not kill the tests
        UnixSocket.setTimeouts(fd, seconds: 3)
        var addr = try UnixSocket.address(path)
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        #expect(r == 0)
        return fd
    }

    /// Callers that connect and say nothing hold a slot for at most 2 s each; past the cap, a
    /// connection is closed at once with no reply, and a request after they time out is served.
    @Test func connectionsPastTheCapAreClosedUnanswered() throws {
        let server = HelperSocketServer(path: path, mode: 0o600, authorize: { _ in true },
                                        handle: { _, _ in HelperResponse(ok: true) })
        try server.bind()
        Thread { server.serve() }.start()
        defer { server.stop() }
        let idle = try (0..<HelperSocketServer.maxConcurrent).map { _ in try connectIdle() }
        defer { idle.forEach { close($0) } }
        Thread.sleep(forTimeInterval: 0.3)
        let extra = try connectIdle()
        let start = Date()
        UnixSocket.writeMessage(extra, Data(#"{"protocolVersion":1,"command":"status"}"#.utf8))
        #expect(UnixSocket.readMessage(extra, limit: 65_536).isEmpty, "closed without a reply")
        #expect(Date().timeIntervalSince(start) < 1)
        close(extra)
        Thread.sleep(forTimeInterval: Double(HelperSocketServer.readTimeoutSeconds) + 0.5)
        let r = try HelperClient.send(HelperRequest(command: .status), socketPath: path)
        #expect(r.ok, "slots come back once the idle callers time out")
    }

    /// Security audit L3: a reply bigger than the socket's buffer, to a caller that never reads it,
    /// gives up after the reply's overall deadline, not only after each write's own timeout.
    @Test func aReplyNobodyReadsGivesUpByItsDeadline() throws {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { close(pair[0]); close(pair[1]) }
        UnixSocket.setTimeouts(pair[0], seconds: 3)
        let start = Date()
        let ok = UnixSocket.writeMessage(pair[0], Data(repeating: 0x41, count: 4_000_000), within: 0.3)
        #expect(!ok)
        #expect(Date().timeIntervalSince(start) < 1.5)
    }

    /// The caller the deadline is for: one that keeps reading its reply, a byte at a time. Each byte it
    /// takes makes room for the next, so no single write ever waits long; the reply still gives up by
    /// its deadline in all.
    @Test func aReplyReadOneByteAtATimeGivesUpByItsDeadline() throws {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        let writer = pair[0], reader = pair[1]
        defer { close(writer); close(reader) }
        UnixSocket.noSigPipe(writer)
        UnixSocket.setTimeouts(writer, seconds: 3)
        UnixSocket.setTimeouts(reader, seconds: 1)
        let stop = LockedCount(), ended = DispatchSemaphore(value: 0)
        Thread {
            var byte: UInt8 = 0
            let until = Date().addingTimeInterval(4)
            while stop.value == 0, Date() < until { if read(reader, &byte, 1) <= 0 { break }; usleep(50_000) }
            ended.signal()
        }.start()
        let start = Date()
        let ok = UnixSocket.writeMessage(writer, Data(repeating: 0x41, count: 200_000), within: 0.3)
        let took = Date().timeIntervalSince(start)
        stop.add(); ended.wait()
        #expect(!ok)
        #expect(took < 1.5, "gave up after \(String(format: "%.1f", took)) s; the deadline was 0.3 s")
    }

    /// Through the server: eight callers that ask for a big reply and read it a byte at a time hold
    /// every slot, but only until the reply's deadline; then the app is served.
    @Test func slowReadersOfABigReplyFreeTheirSlotsByTheDeadline() throws {
        let big = String(repeating: "x", count: 200_000)
        let server = HelperSocketServer(path: path, mode: 0o600, authorize: { _ in true },
                                        handle: { req, _ in HelperResponse(ok: true, error: req.command == .checkStatus ? big : nil) })
        try server.bind()
        Thread { server.serve() }.start()
        defer { server.stop() }
        let ask = try JSONEncoder().encode(HelperRequest(command: .checkStatus))
        let stop = LockedCount(), done = DispatchGroup()
        var slow: [Int32] = []
        for _ in 0..<HelperSocketServer.maxConcurrent {
            let fd = try connectIdle()
            UnixSocket.writeMessage(fd, ask)
            slow.append(fd)
            done.enter()
            Thread {
                var byte: UInt8 = 0
                while stop.value == 0 { if read(fd, &byte, 1) <= 0 { break }; usleep(100_000) }
                done.leave()
            }.start()
        }
        defer { stop.add(); done.wait(); slow.forEach { close($0) } }
        Thread.sleep(forTimeInterval: Double(HelperSocketServer.readTimeoutSeconds) + 1)
        let r = try? HelperClient.send(HelperRequest(command: .status), socketPath: path)
        #expect(r?.ok == true, "3 s on, the slow readers still hold every slot")
    }

    /// A caller trickling a byte every half second still gets cut off after 2 s in all.
    @Test func aTricklingCallerIsCutOffAfterTwoSecondsInAll() throws {
        let server = HelperSocketServer(path: path, mode: 0o600, authorize: { _ in true },
                                        handle: { _, _ in HelperResponse(ok: true) })
        try server.bind()
        Thread { server.serve() }.start()
        defer { server.stop() }
        let fd = try connectIdle()
        defer { close(fd) }
        let start = Date()
        var sentAll = true
        for b in Array("{\"protocolVersion\":1,".utf8) {
            var byte = b
            if write(fd, &byte, 1) != 1 { sentAll = false; break }
            Thread.sleep(forTimeInterval: 0.5)
            if Date().timeIntervalSince(start) > 4 { break }
        }
        let reply = UnixSocket.readMessage(fd, limit: 65_536)
        let r = try? JSONDecoder().decode(HelperResponse.self, from: reply)
        #expect(!sentAll || r?.error == "Malformed request", "cut off with what it had sent")
        #expect(Date().timeIntervalSince(start) < 5)
    }

    /// Only root can give the socket to root:admin. Anyone else gets an error and no socket file,
    /// never a socket left with looser permissions.
    @Test func ifTheSocketCantBeGivenToTheGroupNothingIsLeftListening() throws {
        guard geteuid() != 0 else { return }
        let server = HelperSocketServer(path: path, mode: 0o660, group: HelperIPC.adminGroup,
                                        authorize: { _ in true }, handle: { _, _ in HelperResponse(ok: true) })
        #expect(throws: (any Error).self) { try server.bind() }
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}
