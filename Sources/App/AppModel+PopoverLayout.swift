import Foundation

// App-side, not in Core: Core is part of the helper's build ID, and a drag in Settings is no business of
// the helper's.
extension PopoverLayout {
    /// Moves a section to another's place (a drop on that row): dragged down, it lands after it; dragged
    /// up, before it. True if anything moved.
    @discardableResult
    mutating func move(_ s: Section, onto target: Section) -> Bool {
        guard s != target, let from = entries.firstIndex(where: { $0.section == s }),
              let to = entries.firstIndex(where: { $0.section == target }) else { return false }
        // Removing at `from` and inserting at `to` is a move by their difference.
        move(s, by: to - from)
        return true
    }
}
