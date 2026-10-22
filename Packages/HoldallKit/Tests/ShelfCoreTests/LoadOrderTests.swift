import Foundation
import Testing

@testable import ShelfCore

@Suite("LoadOrder")
struct LoadOrderTests {
    /// A list that starts every load it is handed, as the item list does, and finishes them when told.
    private struct List {
        var order: LoadOrder
        var loading: Set<Int> = []
        var done: Set<Int> = []
        var looks = 0
        let total: Int

        init(total: Int, limit: Int = 100, keptForScreen: Int = 0) {
            self.total = total
            order = LoadOrder(limit: limit, keptForScreen: keptForScreen)
        }

        mutating func take(visible: IndexSet = []) -> [Int] {
            let (loading, done) = (loading, done)
            var looks = 0
            let taken = order.take(of: total, visible: visible, loading: Array(loading)) { index in
                looks += 1
                return !loading.contains(index) && !done.contains(index)
            }
            self.looks += looks
            self.loading.formUnion(taken)
            return taken
        }

        mutating func finish(_ indexes: some Sequence<Int>) {
            loading.subtract(indexes)
            done.formUnion(indexes)
        }
    }

    @Test func takesFromTheTopWhenNothingIsOnScreen() {
        var list = List(total: 10, limit: 3)
        #expect(list.take() == [0, 1, 2])
        #expect(list.take() == [])
        list.finish([0, 2])
        #expect(list.take() == [3, 4])
    }

    @Test func takesEntriesOnScreenFirst() {
        var list = List(total: 10, limit: 4)
        #expect(list.take(visible: IndexSet(5..<8)) == [5, 6, 7, 0])
        list.finish([5, 6, 7, 0])
        // Still on screen but already loaded: the rest come from the top, without those.
        #expect(list.take(visible: IndexSet(5..<8)) == [1, 2, 3, 4])
        list.finish(1...4)
        #expect(list.take(visible: IndexSet(5..<8)) == [8, 9])
        list.finish([8, 9])
        #expect(list.take() == [])
    }

    @Test func rowsScrolledIntoViewGoAhead() {
        var list = List(total: 100, limit: 2)
        #expect(list.take() == [0, 1])
        list.finish([0, 1])
        #expect(list.take(visible: IndexSet(60..<62)) == [60, 61])
        list.finish([60, 61])
        #expect(list.take(visible: IndexSet(60..<62)) == [2, 3])
    }

    @Test func skipsEntriesAlreadyLoaded() {
        var list = List(total: 8, limit: 3)
        list.done = [0, 2, 4, 5]
        #expect(list.take(visible: [4, 5, 6]) == [6, 1, 3])
        list.finish([6, 1, 3])
        #expect(list.take() == [7])
    }

    @Test func ignoresRowsOnScreenPastTheEnd() {
        // The browser can still show rows of entries that were just replaced by fewer.
        var list = List(total: 3, limit: 5)
        #expect(list.take(visible: IndexSet(2..<9)) == [2, 0, 1])
    }

    @Test func leavesRoomForRowsOnScreen() {
        var list = List(total: 100, limit: 4, keptForScreen: 2)
        // Two of four kept for rows on screen: only two go to the rest.
        #expect(list.take() == [0, 1])
        #expect(list.take() == [])
        // Rows scrolled into view take what was kept, at once.
        #expect(list.take(visible: IndexSet(60..<63)) == [60, 61])
        #expect(list.take(visible: IndexSet(60..<63)) == [])
        list.finish([0])
        #expect(list.take(visible: IndexSet(60..<63)) == [62])
    }

    @Test func rowsScrolledPastDontHoldUpTheRowsOnScreen() {
        var list = List(total: 100, limit: 4, keptForScreen: 2)
        // A screenful of slow reads takes every load.
        #expect(list.take(visible: IndexSet(0..<5)) == [0, 1, 2, 3])
        #expect(list.take(visible: IndexSet(0..<5)) == [])
        // Scrolled away, still loading: rows now on screen get the two kept loads on top, and no more.
        #expect(list.take(visible: IndexSet(50..<55)) == [50, 51])
        #expect(list.take(visible: IndexSet(70..<75)) == [])
        // Nothing off screen starts while the list is over its limit.
        list.finish([0, 1, 2])
        #expect(list.take(visible: IndexSet(50..<55)) == [52])
        #expect(list.take() == [])
    }

    @Test func looksAtEachEntryOnceUntilRestarted() {
        let total = 1000
        var list = List(total: total, limit: 8)
        list.done = Set(0..<900)
        while true {
            let taken = list.take()
            guard !taken.isEmpty else { break }
            list.finish(taken)
        }
        // Each check from the top happens once, however many turns the list took.
        #expect(list.looks == total)
        #expect(list.done == Set(0..<total))
        // Once everything was handed out, scrolling costs no checks.
        #expect(!list.order.hasMore(of: total))
        #expect(list.take(visible: IndexSet(500..<520)) == [])
        #expect(list.looks == total)

        // Loads dropped, as when the list closes: after a restart they are handed out again.
        list.done.subtract(900..<total)
        list.order.restart()
        #expect(list.take() == Array(900..<908))
    }
}
