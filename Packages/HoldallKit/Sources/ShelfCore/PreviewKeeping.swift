import Foundation

/// Which content previews a shelf keeps: those of what is on screen, and for a list a margin around it, so that
/// memory follows what can be seen rather than how much a shelf holds. A preview let go is kept a while longer by the
/// shared `ThumbnailCache`, so scrolling back usually finds it there.
///
/// A thousand pictures dropped at once made a thousand previews, about 80 MB, for a pile that shows four; opening the
/// list made a thousand more.
public enum PreviewKeeping {
    /// Entries kept either side of those on screen, at least: enough for a few rows of a grid to be ready before
    /// they scroll into view.
    public static let minimumMargin = 24

    /// The entries of a list of `count` whose previews to have: those in `visible` first, then outward from them a
    /// row at a time, as far again as what is on screen and at least `minimumMargin`. Before the list knows what it
    /// shows (`visible` is empty), the top.
    public static func wanted(visible: IndexSet, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let onScreen = visible.filteredIndexSet { 0 <= $0 && $0 < count }
        guard let first = onScreen.first, let last = onScreen.last else {
            return Array(0..<min(count, minimumMargin))
        }
        let margin = max(onScreen.count, minimumMargin)
        var wanted = Array(onScreen)
        wanted.reserveCapacity(onScreen.count + 2 * margin)
        for distance in 1...margin {
            if last + distance < count { wanted.append(last + distance) }
            if first - distance >= 0 { wanted.append(first - distance) }
        }
        return wanted
    }

    public struct Plan<Key: Hashable> {
        /// Wanted, and neither held nor loading: to start loading, in this order.
        public let load: [Key]
        /// Held, and no longer wanted.
        public let drop: Set<Key>
        /// Loading, and no longer wanted.
        public let stop: Set<Key>
    }

    /// What to do to have the previews `wanted`, holding `held` with `loading` on their way.
    public static func plan<Key: Hashable>(wanted: [Key], held: Set<Key>, loading: Set<Key>) -> Plan<Key> {
        let wantedSet = Set(wanted)
        var seen = held.union(loading)
        let load = wanted.filter { seen.insert($0).inserted }
        return Plan(load: load, drop: held.subtracting(wantedSet), stop: loading.subtracting(wantedSet))
    }
}
