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

        if delta == 0 {
            var reloaded = IndexSet()
            for index in old.indices {
                guard id(old[index]) == id(new[index]) else { return .reload }
                if old[index] != new[index] {
                    reloaded.insert(index)
                }
            }
            return .updates(removed: [], inserted: [], reloaded: reloaded)
        }

        if delta < 0 {
            // Pure removal: `new` must be an order-preserving subsequence of `old`.
            var removed = IndexSet()
            var reloaded = IndexSet()
            var oldIndex = 0
            var newIndex = 0
            while oldIndex < old.count && newIndex < new.count {
                if id(old[oldIndex]) == id(new[newIndex]) {
                    if old[oldIndex] != new[newIndex] {
                        reloaded.insert(newIndex)
                    }
                    oldIndex += 1
                    newIndex += 1
                } else {
                    removed.insert(oldIndex)
                    oldIndex += 1
                }
            }
            guard newIndex == new.count else { return .reload }
            while oldIndex < old.count {
                removed.insert(oldIndex)
                oldIndex += 1
            }
            return .updates(removed: removed, inserted: [], reloaded: reloaded)
        }

        // Pure insertion: `old` must be an order-preserving subsequence of `new`.
        var inserted = IndexSet()
        var reloaded = IndexSet()
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < old.count && newIndex < new.count {
            if id(old[oldIndex]) == id(new[newIndex]) {
                if old[oldIndex] != new[newIndex] {
                    reloaded.insert(newIndex)
                }
                oldIndex += 1
                newIndex += 1
            } else {
                inserted.insert(newIndex)
                newIndex += 1
            }
        }
        guard oldIndex == old.count else { return .reload }
        while newIndex < new.count {
            inserted.insert(newIndex)
            newIndex += 1
        }
        return .updates(removed: [], inserted: inserted, reloaded: reloaded)
    }
}
