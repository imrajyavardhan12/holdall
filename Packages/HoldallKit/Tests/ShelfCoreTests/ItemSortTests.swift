import Foundation
import Testing

@testable import ShelfCore

@Suite("ItemSort")
struct ItemSortTests {
    struct Entry: Equatable {
        let name: String
        let kind: String
        let bytes: Int64?
    }

    let sample = [
        Entry(name: "Report 10.pdf", kind: "PDF document", bytes: 500),
        Entry(name: "Report 2.pdf", kind: "PDF document", bytes: 2000),
        Entry(name: "Notes.txt", kind: "Plain text", bytes: nil),
        Entry(name: "Archive.zip", kind: "ZIP archive", bytes: 1000),
    ]

    @Test func dateAddedKeepsTheInputOrder() {
        let result = ItemSort.added.ordered(sample, name: \.name, kind: \.kind, byteCount: \.bytes)
        #expect(result == sample)
    }

    @Test func nameUsesNaturalOrder() {
        let result = ItemSort.name.ordered(sample, name: \.name, kind: \.kind, byteCount: \.bytes)
        #expect(result.map(\.name) == ["Archive.zip", "Notes.txt", "Report 2.pdf", "Report 10.pdf"])
    }

    @Test func kindGroupsByKindThenByName() {
        let result = ItemSort.kind.ordered(sample, name: \.name, kind: \.kind, byteCount: \.bytes)
        #expect(result.map(\.name) == ["Report 2.pdf", "Report 10.pdf", "Notes.txt", "Archive.zip"])
    }

    @Test func sizeOrdersLargestFirstWithUnknownLast() {
        let result = ItemSort.size.ordered(sample, name: \.name, kind: \.kind, byteCount: \.bytes)
        #expect(result.map(\.name) == ["Report 2.pdf", "Archive.zip", "Report 10.pdf", "Notes.txt"])
    }
}
