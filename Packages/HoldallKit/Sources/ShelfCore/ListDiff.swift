import Foundation

/// Linear-time incremental diff for a shelf's item list.
///
/// Computes exact index-set updates for pure removals, pure insertions, and in-place content changes (such as a rename)
/// up to `maxChanges` items, falling back to `.reload` for empty transitions, sort reorders, or large bulk drops so
/// 1,000-item updates stay fast and AppKit batch updates stay strictly consistent.
public enum ListDiff {
    public enum Plan: Equatable, Sendable {
        case reload
        /// Incremental updates: `removed` uses `old` indexes; `inserted` and `reloaded` use `new` indexes.
        case updates(removed: IndexSet, inserted: IndexSet, reloaded: IndexSet)
    }

    public static func plan<T: Equatable, ID: Equatable>(
        from old: [T], to new: [T], id: (T) -> ID, maxChanges: Int = 24
    ) -> Plan {
        guard !old.isEmpty, !new.isEmpty else { return .reload }
        let delta = new.count - old.count
        guard abs(delta) <= maxChanges else { return .reload }

        // Only removals, only insertions or only changes: the items in both lists must be in the same order.
        var removed = IndexSet()
        var inserted = IndexSet()
        var reloaded = IndexSet()
        var (oldIndex, newIndex) = (0, 0)
        while oldIndex < old.count || newIndex < new.count {
            if oldIndex < old.count, newIndex < new.count, id(old[oldIndex]) == id(new[newIndex]) {
                if old[oldIndex] != new[newIndex] { reloaded.insert(newIndex) }
                oldIndex += 1
                newIndex += 1
            } else if delta < 0, oldIndex < old.count {
                removed.insert(oldIndex)
                oldIndex += 1
            } else if delta > 0, newIndex < new.count {
                inserted.insert(newIndex)
                newIndex += 1
            } else {
                return .reload
            }
        }
        return .updates(removed: removed, inserted: inserted, reloaded: reloaded)
    }
}
