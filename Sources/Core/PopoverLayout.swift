import Foundation

/// Which sections the menu-bar popover shows, and in what order.
///
/// The mode banner, notices, the battery readout and the footer are not sections: they always show,
/// because they say whether Plateau is in control at all.
public struct PopoverLayout: Equatable, Sendable {
    public enum Section: String, Codable, CaseIterable, Sendable {
        case limit, actions, keepAwake, powerFlow, stats, history

        public var title: String {
            switch self {
            case .limit: return "Limit gauge"
            case .actions: return "Actions"
            case .keepAwake: return "Keep awake"
            case .powerFlow: return "Power flow"
            case .stats: return "Battery details"
            case .history: return "Last 24 hours chart"
            }
        }
    }

    public enum Preset: String, CaseIterable, Sendable {
        case standard, minimalist, powerUser

        public var title: String {
            switch self {
            case .standard: return "Standard"
            case .minimalist: return "Minimalist"
            case .powerUser: return "Power user"
            }
        }
    }

    public struct Entry: Codable, Hashable, Sendable {
        public var section: Section
        public var visible: Bool
        public init(_ section: Section, _ visible: Bool) { self.section = section; self.visible = visible }
    }

    /// Every section exactly once, in display order.
    public private(set) var entries: [Entry]

    public init(preset: Preset = .standard) { entries = Self.entries(for: preset) }
    private init(entries: [Entry]) { self.entries = entries }

    static func entries(for preset: Preset) -> [Entry] {
        switch preset {
        case .standard:
            return [.init(.limit, true), .init(.actions, true), .init(.keepAwake, true), .init(.powerFlow, true),
                    .init(.stats, true), .init(.history, false)]
        case .minimalist:
            return [.init(.limit, true), .init(.actions, true), .init(.keepAwake, false), .init(.powerFlow, false),
                    .init(.stats, false), .init(.history, false)]
        case .powerUser:
            return [.init(.limit, true), .init(.actions, true), .init(.powerFlow, true), .init(.history, true),
                    .init(.stats, true), .init(.keepAwake, true)]
        }
    }

    public var visibleSections: [Section] { entries.filter(\.visible).map(\.section) }

    /// The preset this layout matches exactly, or nil once it's been customised.
    public var preset: Preset? { Preset.allCases.first { Self.entries(for: $0) == entries } }

    public func isVisible(_ s: Section) -> Bool { entries.first { $0.section == s }?.visible ?? false }

    public mutating func setVisible(_ s: Section, _ visible: Bool) {
        guard let i = entries.firstIndex(where: { $0.section == s }) else { return }
        entries[i].visible = visible
    }

    public func canMove(_ s: Section, by offset: Int) -> Bool {
        guard let i = entries.firstIndex(where: { $0.section == s }) else { return false }
        return entries.indices.contains(i + offset) && offset != 0
    }

    /// Moves a section up (negative) or down (positive). Out-of-range moves do nothing.
    public mutating func move(_ s: Section, by offset: Int) {
        guard canMove(s, by: offset), let i = entries.firstIndex(where: { $0.section == s }) else { return }
        let e = entries.remove(at: i)
        entries.insert(e, at: i + offset)
    }

    /// Moves a section to another's place (a drop on that row): dragged down, it lands after it; dragged
    /// up, before it. True if anything moved.
    @discardableResult
    public mutating func move(_ s: Section, onto target: Section) -> Bool {
        guard s != target, let from = entries.firstIndex(where: { $0.section == s }),
              let to = entries.firstIndex(where: { $0.section == target }) else { return false }
        let e = entries.remove(at: from)
        entries.insert(e, at: to)
        return true
    }

    public mutating func apply(_ preset: Preset) { entries = Self.entries(for: preset) }
}

extension PopoverLayout: Codable {
    private struct Raw: Decodable { var section: String; var visible: Bool? }

    /// Tolerant: unknown sections (from a newer version) are dropped, duplicates keep their first
    /// place, and sections this version knows but the file lacks are added at the end, hidden.
    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode([Raw].self)) ?? []
        var seen = Set<Section>()
        var out: [Entry] = []
        for r in raw {
            guard let s = Section(rawValue: r.section), !seen.contains(s) else { continue }
            seen.insert(s)
            out.append(Entry(s, r.visible ?? true))
        }
        if out.isEmpty {
            out = Self.entries(for: .standard)
        } else {
            for s in Section.allCases where !seen.contains(s) { out.append(Entry(s, false)) }
        }
        self.init(entries: out)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(entries)
    }
}
