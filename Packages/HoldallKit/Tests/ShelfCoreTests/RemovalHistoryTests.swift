import Foundation
import Testing

@testable import ShelfCore

@Suite("RemovalHistory")
struct RemovalHistoryTests {
    func item(_ name: String) -> ShelfItem {
        ShelfItem(url: URL(fileURLWithPath: "/tmp/\(name)"), origin: .userFile)
    }

    @Test func restoresRemovedItemsAtTheirOriginalPositions() {
        let a = item("a.txt")
        let b = item("b.txt")
        let c = item("c.txt")
        let d = item("d.txt")
        let initial = [a, b, c, d]

        var history = RemovalHistory()
        history.record(removing: [b.id, d.id], from: initial)
        let remaining = [a, c]

        guard let batch = history.pop() else {
            Issue.record("Expected a recorded removal")
            return
        }
        let outcome = RemovalHistory.restore(batch, into: remaining)
        #expect(outcome.items == initial)
        #expect(outcome.restored == [b, d])
        #expect(history.isEmpty)
    }

    @Test func skipsItemsAlreadyBackOnTheShelf() {
        let a = item("a.txt")
        let b = item("b.txt")
        var history = RemovalHistory()
        history.record(removing: [a.id, b.id], from: [a, b])

        // Re-added a file at the same path as `a` under a new identity.
        let readdedA = ShelfItem(url: a.url, origin: .userFile)
        let batch = history.pop()!
        let outcome = RemovalHistory.restore(batch, into: [readdedA])
        #expect(outcome.restored == [b])
        #expect(outcome.items.map(\.url) == [readdedA.url, b.url])
    }

    @Test func dropsOldestBatchesPastCapacity() {
        var history = RemovalHistory(capacity: 2)
        let items = (0..<3).map { item("file-\($0).txt") }
        for current in items {
            history.record(removing: [current.id], from: [current])
        }
        #expect(history.count == 2)
        #expect(history.pop()?.first?.item == items[2])
        #expect(history.pop()?.first?.item == items[1])
        #expect(history.pop() == nil)
    }
}
