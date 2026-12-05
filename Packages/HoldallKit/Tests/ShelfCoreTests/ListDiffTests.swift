import Foundation
import ShelfCore
import Testing

@Suite("ListDiff")
struct ListDiffTests {
    private struct Row: Equatable {
        let id: String
        let label: String
    }

    private func row(_ id: String, _ label: String? = nil) -> Row {
        Row(id: id, label: label ?? id)
    }

    @Test func emptyTransitionsFallBackToReload() {
        #expect(ListDiff.plan(from: [Row](), to: [row("a")], id: \.id) == .reload)
        #expect(ListDiff.plan(from: [row("a")], to: [Row](), id: \.id) == .reload)
        #expect(ListDiff.plan(from: [Row](), to: [Row](), id: \.id) == .reload)
    }

    @Test func detectsPureRemovalsAtAnyPosition() {
        let old = [row("a"), row("b"), row("c"), row("d")]
        let new = [row("a"), row("d")]
        #expect(
            ListDiff.plan(from: old, to: new, id: \.id) == .updates(removed: [1, 2], inserted: [], reloaded: []))
    }

    @Test func detectsPureInsertionsAtAnyPosition() {
        let old = [row("b"), row("d")]
        let new = [row("a"), row("b"), row("c"), row("d"), row("e")]
        #expect(
            ListDiff.plan(from: old, to: new, id: \.id) == .updates(removed: [], inserted: [0, 2, 4], reloaded: []))
    }

    @Test func detectsInPlaceRenamesWithoutRebuildingList() {
        let old = [row("a", "Draft.txt"), row("b", "Notes.txt")]
        let new = [row("a", "Final.txt"), row("b", "Notes.txt")]
        #expect(ListDiff.plan(from: old, to: new, id: \.id) == .updates(removed: [], inserted: [], reloaded: [0]))
    }

    @Test func reordersAndLargeBulkChangesFallBackToReload() {
        let old = [row("a"), row("b"), row("c")]
        let swapped = [row("b"), row("a"), row("c")]
        #expect(ListDiff.plan(from: old, to: swapped, id: \.id) == .reload)

        let huge = (0..<30).map { row("\($0)") }
        #expect(ListDiff.plan(from: [row("0")], to: huge, id: \.id, maxChanges: 24) == .reload)

        // Simultaneous removal and insertion (same length, different IDs) also reloads.
        #expect(ListDiff.plan(from: [row("a"), row("b")], to: [row("a"), row("c")], id: \.id) == .reload)
    }
}
