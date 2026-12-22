import Foundation
import Testing

@Suite("Setup store")
struct SetupStoreTests {
    let stamp = "Mac16,7 macOS 26C62"
    let folder: String

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-setup-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    var store: SetupStore { SetupStore(folder: folder, requireRoot: false) }
    var policyPath: String { folder + "/helper-policy.json" }

    func policy() throws -> WritePolicy {
        try JSONDecoder().decode(WritePolicy.self, from: Data(contentsOf: URL(fileURLWithPath: policyPath)))
    }

    func writePolicy(_ p: WritePolicy) throws {
        try JSONEncoder().encode(p).write(to: URL(fileURLWithPath: policyPath))
    }

    /// Security audit L1: a switch counts only when the version of the check that passed, kept beside it
    /// in the policy file, is that check's current version.
    @Test func aPassRecordsTheChecksVersionInThePolicy() throws {
        try store.enable(.powerMode, evidence: "checked", stamp: stamp)
        try store.enable(.adapterControl, evidence: "checked", stamp: stamp)
        #expect(try policy().checkVersions == ["powerMode": SetupFeature.powerMode.checkVersion,
                                               "adapterControl": SetupFeature.adapterControl.checkVersion])
        let (loaded, note) = WritePolicy.load(data: try Data(contentsOf: URL(fileURLWithPath: policyPath)), ownerUID: 0, mode: 0o644,
                                              identity: MachineIdentity(model: "Mac16,7", osBuild: "26C62"))
        #expect(loaded.powerMode && loaded.adapterControl, "\(note)")
    }

    /// The files from before the key existed were all written by version 1 of each check, so a missing
    /// entry means 1: what passed version 1 keeps counting while its check is still at 1.
    @Test func aSwitchFromAnotherVersionOfItsCheckIsLoadedOff() throws {
        let stamp = self.stamp
        func load(_ versions: [String: Int]) throws -> (WritePolicy, String) {
            var p = WritePolicy(adapterControl: true, macOSChargeLimit: true, powerMode: true,
                                verifiedOn: ["adapterControl": stamp, "macOSChargeLimit": stamp, "powerMode": stamp])
            p.checkVersions = versions
            return WritePolicy.load(data: try JSONEncoder().encode(p), ownerUID: 0, mode: 0o644,
                                    identity: MachineIdentity(model: "Mac16,7", osBuild: "26C62"))
        }
        let (old, note) = try load([:])                 // Energy Mode's check is at 2 now
        #expect(old.adapterControl && old.macOSChargeLimit && !old.powerMode)
        #expect(note.contains("Its check has changed since it passed, so disabled until the new check passes: powerMode."), "\(note)")
        #expect(try load(["powerMode": SetupFeature.powerMode.checkVersion]).0.powerMode)
        // A version this build doesn't know (a policy kept across a downgrade) doesn't count either.
        #expect(try !load(["powerMode": SetupFeature.powerMode.checkVersion + 1]).0.powerMode)
        #expect(try !load(["adapterControl": 0]).0.adapterControl)
    }

    /// Switching a feature off and on again by a new pass keeps one entry, at the version that passed.
    @Test func switchingOffKeepsTheVersionAndANewPassRewritesIt() throws {
        try store.enable(.powerMode, evidence: "checked", stamp: stamp)
        try store.disable(.powerMode)
        #expect(try policy().checkVersions["powerMode"] == SetupFeature.powerMode.checkVersion)
        #expect(try !policy().powerMode)
    }

    /// Kiln review (minor 3): the check's thread and the service queue both read, change and rewrite the
    /// policy. Changes made at the same moment must all land, and no write may fail on a shared temp name.
    @Test func changesFromSeveralThreadsAllLand() throws {
        let features: [SetupFeature] = [.powerMetrics, .powerMode, .adapterControl, .macOSChargeLimit]
        let folder = self.folder, stamp = self.stamp
        let failures = LockedCount()
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            // A store each, as the runner and the service may hold their own.
            let store = SetupStore(folder: folder, requireRoot: false)
            do { try store.enable(features[i % 4], evidence: "run \(i)", stamp: stamp) }
            catch { failures.add() }
        }
        #expect(failures.value == 0)
        let p = try policy()
        #expect(p.powerMetrics && p.powerMode && p.adapterControl && p.macOSChargeLimit)
    }

    @Test func enableMergesOneKey() throws {
        try writePolicy(WritePolicy(adapterControl: true, evidence: ["adapterControl": "by hand"], verifiedOn: ["adapterControl": stamp]))
        try store.enable(.macOSChargeLimit, evidence: "checked by Plateau on this Mac, 2026-12-22, PASS", stamp: stamp)
        let p = try policy()
        #expect(p.adapterControl && p.macOSChargeLimit)
        #expect(p.evidence == ["adapterControl": "by hand", "macOSChargeLimit": "checked by Plateau on this Mac, 2026-12-22, PASS"])
        #expect(p.verifiedOn["macOSChargeLimit"] == stamp)
        #expect(p.verifiedOn["adapterControl"] == stamp)
        let mode = (try FileManager.default.attributesOfItem(atPath: policyPath)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o644)
    }

    @Test func enableWithNoPolicyCreatesIt() throws {
        try store.enable(.powerMetrics, evidence: "e", stamp: stamp)
        let p = try policy()
        #expect(p.powerMetrics)
        #expect(!p.adapterControl && !p.macOSChargeLimit && !p.powerMode)
    }

    @Test func disableKeepsTheRest() throws {
        try writePolicy(WritePolicy(adapterControl: true, macOSChargeLimit: true,
                                    verifiedOn: ["adapterControl": stamp, "macOSChargeLimit": stamp]))
        try store.disable(.adapterControl)
        let p = try policy()
        #expect(!p.adapterControl)
        #expect(p.macOSChargeLimit)
        #expect(p.verifiedOn["macOSChargeLimit"] == stamp)
    }

    @Test func writtenPolicyLoadsAsEnabled() throws {
        try store.enable(.adapterControl, evidence: "e", stamp: stamp)
        let data = try Data(contentsOf: URL(fileURLWithPath: policyPath))
        let identity = MachineIdentity(model: "Mac16,7", osBuild: "26C62")
        let (p, note) = WritePolicy.load(data: data, ownerUID: 0, mode: 0o644, identity: identity)
        #expect(p.adapterControl)
        #expect(note == "Policy loaded.")
    }

    /// A policy the helper wouldn't trust (not root's, or writable by others) is never merged into the
    /// root-owned file the store writes: that would make its switches trusted.
    @Test func anUntrustedPolicyIsNotMergedIn() throws {
        let planted = try JSONEncoder().encode(WritePolicy(adapterControl: true, verifiedOn: ["adapterControl": stamp]))
        let userOwned = FileTrust.Opened.file(data: planted, ownerUID: 501, mode: 0o644)
        #expect(SetupStore.trustedExisting(userOwned, folderTrusted: true, requireRoot: true) == nil)
        let loose = FileTrust.Opened.file(data: planted, ownerUID: 0, mode: 0o666)
        #expect(SetupStore.trustedExisting(loose, folderTrusted: true, requireRoot: true) == nil)
        let rootsInAnOpenFolder = FileTrust.Opened.file(data: planted, ownerUID: 0, mode: 0o644)
        #expect(SetupStore.trustedExisting(rootsInAnOpenFolder, folderTrusted: false, requireRoot: true) == nil)
        #expect(SetupStore.trustedExisting(rootsInAnOpenFolder, folderTrusted: true, requireRoot: true)?.adapterControl == true)
        #expect(SetupStore.trustedExisting(.missing, folderTrusted: true, requireRoot: true) == nil)
    }

    @Test func consentNeedsRootWhenRequired() throws {
        try Data(#"{"features":["adapterControl"]}"#.utf8).write(to: URL(fileURLWithPath: folder + "/setup-consent.json"))
        #expect(SetupStore(folder: folder, requireRoot: true).consent() == nil)
        #expect(store.consent()?.features == [.adapterControl])
    }

    @Test func recordsRoundTrip() throws {
        let r = CheckRecord(feature: .powerMode, result: .passed, stamp: stamp, checkVersion: 1, helperSource: "abc",
                            finishedAt: Date(timeIntervalSince1970: 1_800_000_000), lines: ["one", "two"])
        try store.save(r)
        #expect(store.record(.powerMode) == r)
        #expect(store.record(.adapterControl) == nil)
    }

    @Test func statusListsEveryFeatureWithConsentAndRecords() throws {
        try Data(#"{"features":["powerMode","adapterControl"]}"#.utf8).write(to: URL(fileURLWithPath: folder + "/setup-consent.json"))
        let r = CheckRecord(feature: .powerMode, result: .failed, detail: "x", stamp: stamp, checkVersion: 1, helperSource: "abc",
                            finishedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try store.save(r)
        let s = store.status(running: nil)
        #expect(s.features.map(\.feature) == SetupFeature.allCases)
        #expect(s.state(.powerMode) == SetupFeatureState(feature: .powerMode, consented: true, record: r))
        #expect(s.state(.adapterControl)?.consented == true)
        #expect(s.state(.powerMetrics)?.consented == false)
    }
}

/// A count several threads can add to.
final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
