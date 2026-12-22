import Foundation
import IOKit

/// The SMC operations Plateau uses, so the helper's safety logic can be tested against a fake.
public protocol SMCAccess: AnyObject {
    func keyInfo(_ key: String) throws -> SMC.KeyInfo
    func read(_ key: String) throws -> (info: SMC.KeyInfo, bytes: [UInt8])
    func write(_ key: String, bytes: [UInt8]) throws
}

extension SMCAccess {
    public func readNumber(_ key: String) -> Double? {
        guard let r = try? read(key) else { return nil }
        return SMC.decodeNumber(type: r.info.type, bytes: r.bytes)
    }
}

extension SMC: SMCAccess {}

/// Minimal AppleSMC client.
///
/// Reading keys works as a normal user. Writing keys requires root and is only
/// ever done by the privileged helper, and only for the whitelisted keys in `SMCKeys`.
public final class SMC {
    public enum SMCError: Error, CustomStringConvertible {
        case serviceNotFound
        case openFailed(kern_return_t)
        case callFailed(kern_return_t)
        case smcResult(UInt8)
        case keyNotFound(String)
        case sizeMismatch(expected: Int, got: Int)
        case notWritable(String)

        public var description: String {
            switch self {
            case .serviceNotFound: return "AppleSMC service not found"
            case .openFailed(let kr): return "IOServiceOpen failed (\(kr))"
            case .callFailed(let kr):
                return kr == kIOReturnNotPrivileged ? "Not privileged (writes need root)" : "IOConnectCallStructMethod failed (\(kr))"
            case .smcResult(let r): return "SMC returned error 0x\(String(r, radix: 16))"
            case .keyNotFound(let k): return "SMC key \(k) not present on this Mac"
            case .sizeMismatch(let e, let g): return "SMC key size mismatch (expected \(e), got \(g))"
            case .notWritable(let k): return "SMC key \(k) isn't one Plateau may write"
            }
        }
    }

    public struct KeyInfo: Equatable, Sendable {
        public let size: Int
        public let type: String
    }

    private static let kernelIndex: UInt32 = 2
    private enum Command: UInt8 { case readBytes = 5, writeBytes = 6, keyAtIndex = 8, readKeyInfo = 9 }
    private static let resultKeyNotFound: UInt8 = 0x84

    private var connection: io_connect_t = 0

    public init() throws {
        precondition(MemoryLayout<PlateauSMCParam>.size == 80, "SMC param struct layout mismatch")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.serviceNotFound }
        defer { IOObjectRelease(service) }
        let kr = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard kr == kIOReturnSuccess else { throw SMCError.openFailed(kr) }
    }

    deinit { if connection != 0 { IOServiceClose(connection) } }

    // MARK: Key encoding

    public static func fourCC(_ s: String) -> UInt32 {
        var v: UInt32 = 0
        for b in s.utf8.prefix(4) { v = (v << 8) | UInt32(b) }
        return v
    }

    public static func string(fromFourCC v: UInt32) -> String {
        let bytes = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Low-level

    private func call(_ input: inout PlateauSMCParam) throws -> PlateauSMCParam {
        var output = PlateauSMCParam()
        var outSize = MemoryLayout<PlateauSMCParam>.size
        let kr = IOConnectCallStructMethod(connection, Self.kernelIndex,
                                           &input, MemoryLayout<PlateauSMCParam>.size,
                                           &output, &outSize)
        guard kr == kIOReturnSuccess else { throw SMCError.callFailed(kr) }
        return output
    }

    public func keyInfo(_ key: String) throws -> KeyInfo {
        var input = PlateauSMCParam()
        input.key = Self.fourCC(key)
        input.data8 = Command.readKeyInfo.rawValue
        let out = try call(&input)
        if out.result == Self.resultKeyNotFound { throw SMCError.keyNotFound(key) }
        guard out.result == 0 else { throw SMCError.smcResult(out.result) }
        return KeyInfo(size: Int(out.keyInfo.dataSize), type: Self.string(fromFourCC: out.keyInfo.dataType))
    }

    public func exists(_ key: String) -> Bool { (try? keyInfo(key)) != nil }

    /// Total number of SMC keys (read-only).
    public func keyCount() -> Int {
        guard let r = try? read("#KEY"), r.bytes.count >= 4 else { return 0 }
        return Int(UInt32(r.bytes[0]) << 24 | UInt32(r.bytes[1]) << 16 | UInt32(r.bytes[2]) << 8 | UInt32(r.bytes[3]))
    }

    /// Key name at an index (read-only enumeration).
    public func key(at index: Int) -> String? {
        var input = PlateauSMCParam()
        input.data8 = Command.keyAtIndex.rawValue
        input.data32 = UInt32(index)
        guard let out = try? call(&input), out.result == 0 else { return nil }
        return Self.string(fromFourCC: out.key)
    }

    public func read(_ key: String) throws -> (info: KeyInfo, bytes: [UInt8]) {
        let info = try keyInfo(key)
        var input = PlateauSMCParam()
        input.key = Self.fourCC(key)
        input.keyInfo.dataSize = UInt32(info.size)
        input.data8 = Command.readBytes.rawValue
        var out = try call(&input)
        if out.result == Self.resultKeyNotFound { throw SMCError.keyNotFound(key) }
        guard out.result == 0 else { throw SMCError.smcResult(out.result) }
        let bytes = withUnsafeBytes(of: &out.bytes) { Array($0.prefix(min(info.size, 32))) }
        return (info, bytes)
    }

    /// Writes raw bytes. Requires root. Size must match the key's declared size.
    public func write(_ key: String, bytes: [UInt8]) throws {
        try SMCKeys.checkWritable(key)
        let info = try keyInfo(key)
        guard info.size == bytes.count else { throw SMCError.sizeMismatch(expected: info.size, got: bytes.count) }
        var input = PlateauSMCParam()
        input.key = Self.fourCC(key)
        input.keyInfo.dataSize = UInt32(info.size)
        input.data8 = Command.writeBytes.rawValue
        withUnsafeMutableBytes(of: &input.bytes) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
        }
        let out = try call(&input)
        guard out.result == 0 else { throw SMCError.smcResult(out.result) }
    }

    // MARK: Decoding

    /// Decodes common numeric SMC types. Returns nil for unknown types.
    public static func decodeNumber(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let raw = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            return Double(Float(bitPattern: raw))
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "ui8 ", "flag":
            return bytes.first.map(Double.init)
        case "hex_":
            return bytes.count == 1 ? Double(bytes[0]) : nil
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            return Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        default:
            return nil
        }
    }

}
