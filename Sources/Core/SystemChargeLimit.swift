import Foundation

/// macOS's own battery charge limit, as `pmset -g battlimit` reports it (read-only).
///
/// Found on this Mac (Mac16,7, macOS 27.3) on 2026-12-17: the battery held at 80%
/// and macOS reported a registered limit: `chargeSocLimitSoc = 80`, `chargeSocLimitReason =
/// manualChargeLimit`, owned by Apple's `PowerUIAgent`. The SMC key `CHLT` read `50 05 05`
/// (0x50 = 80) at the same time. Who set it isn't recorded: System Settings → Battery sets this
/// limit (80–100%), and other battery apps, such as the open-source `batt`, set the same macOS
/// limit. `battlimit` is not in the pmset manual,
/// so this reader treats every field as optional and any output it doesn't recognise as
/// "unknown", never as "no limit".
public struct SystemChargeLimit: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var soc: Int?
        public var reason: String?
        public var terminated: Bool?
        public var drain: Bool?

        public init(soc: Int? = nil, reason: String? = nil, terminated: Bool? = nil, drain: Bool? = nil) {
            self.soc = soc; self.reason = reason; self.terminated = terminated; self.drain = drain
        }

        /// An entry counts only if it names a sane percentage and isn't marked terminated.
        public var isActive: Bool {
            guard let soc, (1...100).contains(soc) else { return false }
            return terminated != true
        }
    }

    public enum Reading: Equatable, Sendable {
        /// pmset said no limits are set.
        case none
        /// One or more entries were parsed.
        case limits([Entry])
        /// pmset failed or printed something this parser doesn't recognise.
        case unknown(String)
    }

    /// What Plateau sets macOS's limit to; the helper refuses anything else. The one place this is decided.
    /// System Settings stops at 80%, but macOS takes less: 75% was taken and held on this Mac (macOS 27.3)
    /// on 2026-12-23, and limits down to 50% are reported on other Macs with macOS 27.
    public static let settableRange = 50...100
    /// The lowest limit System Settings offers.
    public static let systemSettingsMinimum = 80

    public var reading: Reading

    public init(_ reading: Reading) { self.reading = reading }

    /// The limit macOS is enforcing: the lowest active percentage, or nil if none is active or the
    /// reading is unknown.
    public var effectiveLimit: Int? {
        guard case .limits(let entries) = reading else { return nil }
        return entries.filter(\.isActive).compactMap(\.soc).min()
    }

    /// Whether macOS lets the battery charge to full: no limit, or a limit of 100%. Plateau treats the
    /// two alike everywhere, because which of them macOS reports after a 100% write is not yet known on
    /// this Mac (checked live when Top up first runs). Nil when the reading is unknown.
    public var chargesToFull: Bool? {
        switch reading {
        case .unknown: return nil
        case .none: return true
        case .limits: return effectiveLimit.map { $0 >= 100 } ?? true
        }
    }

    /// True when macOS holds a limit the user set themselves (System Settings), as opposed to
    /// Optimized Battery Charging or some other reason.
    public var isManual: Bool {
        guard case .limits(let entries) = reading else { return false }
        return entries.contains { $0.isActive && $0.soc == effectiveLimit && $0.reason == "manualChargeLimit" }
    }

    /// Parses the text `pmset -g battlimit` prints. Only the percentage, reason, terminated and drain
    /// fields are kept; owner process IDs and anything else are dropped.
    public static func parse(_ text: String) -> SystemChargeLimit {
        if text.contains("No battery level limits set") { return SystemChargeLimit(.none) }
        guard text.contains("Battery level limits") else {
            return SystemChargeLimit(.unknown(text.isEmpty ? "pmset printed nothing" : "unrecognised pmset output"))
        }
        var entries: [Entry] = []
        var current: Entry?
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "{" { current = Entry(); continue }
            if line.hasPrefix("}") {
                if let c = current { entries.append(c) }
                current = nil
                continue
            }
            guard current != nil, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.hasSuffix(";") { value.removeLast() }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            switch key {
            case "chargeSocLimitSoc": current?.soc = Int(value)
            case "chargeSocLimitReason": current?.reason = value
            case "Terminated": current?.terminated = Int(value).map { $0 != 0 }
            case "chargeSocLimitDrain": current?.drain = Int(value).map { $0 != 0 }
            default: break
            }
        }
        if entries.isEmpty { return SystemChargeLimit(.unknown("no limit entries found in pmset output")) }
        return SystemChargeLimit(.limits(entries))
    }

    public var isUnknown: Bool { if case .unknown = reading { return true } else { return false } }

    /// One line for the UI.
    /// The summary, knowing the power source: on battery macOS often stops reporting its limit a few
    /// minutes after unplugging, so "no limit" there means "not reported", not "none set".
    public func summary(onCharger: Bool?) -> String {
        if case .none = reading, onCharger == false {
            return "macOS isn't reporting its Charge Limit on battery right now (it often goes quiet a few minutes after unplugging). Connect the charger to read it."
        }
        return summary
    }

    public var summary: String {
        switch reading {
        case .none: return "macOS isn't limiting the charge."
        case .unknown: return "Couldn't read macOS's charge limit."
        case .limits:
            guard let limit = effectiveLimit else { return "macOS isn't limiting the charge." }
            return isManual ? "macOS Charge Limit is holding \(limit)%." : "macOS is holding the charge at \(limit)%."
        }
    }
}
