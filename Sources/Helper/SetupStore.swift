import Foundation
import Darwin

/// The one-password setup's files, in the helper's root-owned folder: the person's consent (written by
/// the install script), one result per feature (`checks/<feature>.json`), and the write policy, which
/// the helper now edits itself, one feature at a time, after that feature's check passes.
///
/// `requireRoot` is false only in tests: then nothing is chowned and no file's owner is checked.
final class SetupStore {
    let folder: String
    private let requireRoot: Bool

    init(folder: String = (WritePolicy.path as NSString).deletingLastPathComponent, requireRoot: Bool = true) {
        self.folder = folder
        self.requireRoot = requireRoot
    }

    var policyPath: String { folder + "/" + (WritePolicy.path as NSString).lastPathComponent }
    var consentPath: String { folder + "/" + (SetupConsent.path as NSString).lastPathComponent }
    var checksFolder: String { folder + "/checks" }
    func recordPath(_ f: SetupFeature) -> String { checksFolder + "/\(f.rawValue).json" }

    // MARK: Reading

    /// The consent, only from a file root wrote and nobody else can change (in production).
    func consent() -> SetupConsent? {
        guard let data = trustedData(consentPath) else { return nil }
        return try? JSONDecoder().decode(SetupConsent.self, from: data)
    }

    func record(_ f: SetupFeature) -> CheckRecord? {
        guard let data = trustedData(recordPath(f)) else { return nil }
        return try? Self.decoder.decode(CheckRecord.self, from: data)
    }

    /// A pass on this Mac and build by the current version of `f`'s check.
    func passes(_ f: SetupFeature, stamp: String) -> Bool { record(f)?.stillCounts(stamp: stamp) == true }

    func status(running: RunningCheck?) -> SetupStatus {
        let agreed = consent()?.features ?? []
        return SetupStatus(running: running, features: SetupFeature.allCases.map {
            SetupFeatureState(feature: $0, consented: agreed.contains($0), record: record($0))
        })
    }

    private func trustedData(_ path: String) -> Data? {
        guard case .file(let data, let uid, let mode) = FileTrust.read(path) else { return nil }
        if requireRoot, uid != 0 || mode & 0o022 != 0 || !FileTrust.folderIsTrusted(path) { return nil }
        return data
    }

    // MARK: Writing

    func save(_ r: CheckRecord) throws {
        try makeFolder(checksFolder)
        try writeAtomically(Self.encoder.encode(r), to: recordPath(r.feature))
    }

    /// One read-change-write of the policy at a time in this process: the check's thread and the service
    /// queue both change it, and a change made between another's read and write would be lost.
    private static let policyLock = NSLock()

    /// Switches one feature on with its evidence and this Mac's stamp, keeping every other key.
    func enable(_ f: SetupFeature, evidence: String, stamp: String) throws {
        try Self.policyLock.withLock {
            var p = existingPolicy() ?? WritePolicy()
            p.setEnabled(f.rawValue, true)
            p.evidence[f.rawValue] = evidence
            p.verifiedOn[f.rawValue] = stamp
            try writePolicy(p)
        }
    }

    /// Switches one feature off, keeping its evidence and every other key.
    func disable(_ f: SetupFeature) throws {
        try Self.policyLock.withLock {
            var p = existingPolicy() ?? WritePolicy()
            p.setEnabled(f.rawValue, false)
            try writePolicy(p)
        }
    }

    /// The policy now on disk, if the helper would trust it. A policy it wouldn't trust (not root's, or
    /// writable by others, or in a folder others can write) is never merged into the root-owned file
    /// written here: that would turn its switches into trusted ones.
    static func trustedExisting(_ opened: FileTrust.Opened, folderTrusted: Bool, requireRoot: Bool) -> WritePolicy? {
        guard case .file(let data, let uid, let mode) = opened else { return nil }
        if requireRoot, uid != 0 || mode & 0o022 != 0 || !folderTrusted { return nil }
        return try? JSONDecoder().decode(WritePolicy.self, from: data)
    }

    private func existingPolicy() -> WritePolicy? {
        Self.trustedExisting(FileTrust.read(policyPath), folderTrusted: FileTrust.folderIsTrusted(policyPath), requireRoot: requireRoot)
    }

    private func writePolicy(_ p: WritePolicy) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try writeAtomically(enc.encode(p), to: policyPath)
    }

    private func makeFolder(_ path: String) throws {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { return }
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        if requireRoot, chown(path, 0, 0) != 0 { throw SetupStoreError.ownership(path) }
    }

    /// A temporary file in the same folder, mode 644 (and root:wheel in production), renamed into place.
    private func writeAtomically(_ data: Data, to path: String) throws {
        let tmp = path + ".tmp-\(getpid())-\(UUID().uuidString)"
        guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o644]) else {
            throw SetupStoreError.write(path)
        }
        if chmod(tmp, 0o644) != 0 || (requireRoot && chown(tmp, 0, 0) != 0) {
            unlink(tmp)
            throw SetupStoreError.ownership(path)
        }
        guard rename(tmp, path) == 0 else { unlink(tmp); throw SetupStoreError.write(path) }
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

enum SetupStoreError: Error, CustomStringConvertible {
    case write(String), ownership(String)
    var description: String {
        switch self {
        case .write(let p): return "couldn't write \(p)"
        case .ownership(let p): return "couldn't make \(p) root-owned with mode 644"
        }
    }
}
