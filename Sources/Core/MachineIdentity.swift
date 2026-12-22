import Foundation
import Darwin

/// Which Mac and which macOS build this is. A write-policy approval names both: a check passed on one
/// macOS build says nothing certain about the next, because the keys and preferences Plateau uses are
/// undocumented and Apple can change what they do in any update.
public struct MachineIdentity: Equatable, Sendable {
    public var model: String
    public var osBuild: String

    public init(model: String, osBuild: String) {
        self.model = model
        self.osBuild = osBuild
    }

    /// How a policy file records it, e.g. "Mac16,7 macOS 25D125".
    public var stamp: String { "\(model) macOS \(osBuild)" }

    public static var current: MachineIdentity {
        MachineIdentity(model: sysctlString("hw.model") ?? "unknown", osBuild: sysctlString("kern.osversion") ?? "unknown")
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        // Up to the terminating NUL, as UTF-8 (sysctl strings are ASCII).
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
