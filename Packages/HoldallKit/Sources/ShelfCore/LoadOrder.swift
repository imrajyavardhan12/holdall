import Foundation

/// Which of a list's entries to load next, and how many at once: those on screen first, then the rest from the top.
///
/// A list hands out a few loads at a time rather than all of them at once, so that rows scrolled into view don't
/// wait behind thousands of others, and lists sharing a queue take turns. Each pick looks at what is on screen then.
/// Some loads are kept for rows on screen, so a row scrolled into view starts loading at once instead of after the
/// loads of rows scrolled past, which may be slow (a large folder's size) and aren't stopped.
public struct LoadOrder: Sendable {
    /// Loads at once, as a rule.
    public let limit: Int
    /// Of `limit`, loads only rows on screen may take. Rows scrolled into view may also take as many beyond `limit`
    /// while rows scrolled past still have loads running.
    public let keptForScreen: Int

    /// Entries before it were passed over from the top: handed out, or not needing a load.
    private var next = 0

    public init(limit: Int, keptForScreen: Int) {
        precondition(0 <= keptForScreen && keptForScreen < limit, "Rows off screen need at least one load")
        self.limit = limit
        self.keptForScreen = keptForScreen
    }

    /// Starts again from the top: call it when the entries change, or loads handed out were dropped.
    public mutating func restart() {
        next = 0
    }

    /// Whether entries of the `total` are left to hand out. Once not, picks find nothing until a `restart`.
    public func hasMore(of total: Int) -> Bool {
        next < total
    }

    /// Indexes below `total` whose entry `needsLoading`, to start loading now: those in `visible` first, then the
    /// rest from the top. `loading` are the entries whose loads are running.
    ///
    /// The caller starts every load it is handed and drops loads only along with a `restart`. Entries passed over
    /// from the top aren't looked at again until then, so taking turns through a long list costs O(n) in all, and
    /// once every entry was handed out, a pick costs nothing.
    public mutating func take(
        of total: Int, visible: IndexSet, loading: [Int], where needsLoading: (Int) -> Bool
    ) -> [Int] {
        guard hasMore(of: total) else { return [] }
        let loadingOffScreen = loading.count { !visible.contains($0) }
        // Rows scrolled past keep their loads; rows now on screen get the kept ones on top, up to that much extra.
        let forScreen = min(limit + keptForScreen, max(limit, loadingOffScreen + keptForScreen))
        let forTheRest = limit - keptForScreen
        var taken: [Int] = []
        for index in visible where index < total {
            guard loading.count + taken.count < forScreen else { return taken }
            if needsLoading(index) {
                taken.append(index)
            }
        }
        // Every entry on screen that needed a load was just taken.
        while loading.count + taken.count < forTheRest, next < total {
            let index = next
            next += 1
            if !visible.contains(index), needsLoading(index) {
                taken.append(index)
            }
        }
        return taken
    }
}
