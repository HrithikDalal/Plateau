import Foundation

/// In-memory SMC: records every write and can fail on demand. No hardware involved.
final class FakeSMC: SMCAccess {
    var keys: [String: (type: String, bytes: [UInt8])]
    var writes: [(key: String, bytes: [UInt8])] = []
    var failingKeys: Set<String> = []
    /// Per-write fault injection: throw, or report success without changing the value.
    var failWrite: (String, [UInt8]) -> Bool = { _, _ in false }
    var ignoreWrite: (String, [UInt8]) -> Bool = { _, _ in false }
    var reads: [String] = []
    /// Per-read fault injection: the key can't be read.
    var failRead: (String) -> Bool = { _ in false }
    /// Called just before each write is applied (used to assert ordering).
    var beforeWrite: (String) -> Void = { _ in }

    init(keys: [String: (type: String, bytes: [UInt8])]) { self.keys = keys }

    /// This development Mac's profile: CHIE (no key to pause charging), and ACLC (the MagSafe light, value 02),
    /// which Plateau no longer reads or writes.
    static func thisMac() -> FakeSMC {
        FakeSMC(keys: ["CHIE": ("hex_", [0x00]), "ACLC": ("ui8 ", [0x02]), "TB0T": ("flt ", [0x98, 0x99, 0xc9, 0x41])])
    }

    /// Keys whose key-info lookup fails with an error other than "not found" (as bf keys do without root).
    var unreadableKeys: Set<String> = []

    func keyInfo(_ key: String) throws -> SMC.KeyInfo {
        // As the real SMC can fail on a present key: the call itself fails (0x84 means "not found").
        if unreadableKeys.contains(key) { throw SMC.SMCError.callFailed(5) }
        guard let k = keys[key] else { throw SMC.SMCError.keyNotFound(key) }
        return SMC.KeyInfo(size: k.bytes.count, type: k.type)
    }
    func read(_ key: String) throws -> (info: SMC.KeyInfo, bytes: [UInt8]) {
        reads.append(key)
        if failRead(key) { throw SMC.SMCError.callFailed(5) }
        return (try keyInfo(key), keys[key]!.bytes)
    }
    func write(_ key: String, bytes: [UInt8]) throws {
        guard keys[key] != nil else { throw SMC.SMCError.keyNotFound(key) }
        if failingKeys.contains(key) || failWrite(key, bytes) { throw SMC.SMCError.smcResult(0x85) }
        beforeWrite(key)
        if ignoreWrite(key, bytes) { writes.append((key, bytes)); return }
        keys[key]!.bytes = bytes
        writes.append((key, bytes))
    }
}
