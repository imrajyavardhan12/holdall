import Foundation
import Testing

@testable import ShelfCore

@Suite("RecentShelfArchive")
struct RecentShelfArchiveTests {
    let scratch: TemporaryDirectory
    let archiveURL: URL

    init() throws {
        scratch = try TemporaryDirectory()
        archiveURL = scratch.url.appendingPathComponent("RecentShelves.json")
    }

    private func makeArchive(capacity: Int = 20) -> RecentShelfArchive {
        RecentShelfArchive(fileURL: archiveURL, capacity: capacity, policy: .plain)
    }

    @Test func missingFileLoadsAsEmpty() throws {
        let archive = makeArchive()
        try archive.load()
        #expect(archive.shelves.isEmpty)
    }

    @Test func archivedShelvesSurviveAReload() throws {
        let file = try scratch.makeFile(named: "notes.txt")
        let archive = makeArchive()
        let saved = try #require(try archive.archive(items: [ShelfItem(url: file, origin: .userFile)]))

        let reloaded = makeArchive()
        try reloaded.load()
        #expect(reloaded.shelves == [saved])
        #expect(reloaded.shelves.first?.items.first?.displayName == "notes.txt")
    }

    @Test func archivedHoldallFilesAreReportedEvenOnceGone() throws {
        let storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
        let saved = try storage.writeText("archived note")
        let userFile = try scratch.makeFile(named: "mine.txt")
        let archive = makeArchive()
        try archive.archive(items: [
            ShelfItem(url: saved, origin: .materialized), ShelfItem(url: userFile, origin: .userFile),
        ])

        let reloaded = makeArchive()
        try reloaded.load()
        let savedPath = ItemStorage.resolvedPath(of: saved)
        #expect(Set(reloaded.materializedFiles.map(ItemStorage.resolvedPath(of:))) == [savedPath])

        // The path recorded in the bookmark still counts after the file itself is gone.
        try FileManager.default.removeItem(at: saved)
        #expect(Set(reloaded.materializedFiles.map(ItemStorage.resolvedPath(of:))).contains(savedPath))
    }

    @Test func newestShelfComesFirstAndCapacityIsEnforced() throws {
        let file = try scratch.makeFile(named: "a.txt")
        let archive = makeArchive(capacity: 2)
        let ids = (0..<3).map { _ in UUID() }
        for id in ids {
            try archive.archive(id: id, items: [ShelfItem(url: file, origin: .userFile)])
        }
        #expect(archive.shelves.map(\.id) == [ids[2], ids[1]])
    }

    @Test func rearchivingTheSameShelfReplacesIt() throws {
        let file = try scratch.makeFile(named: "a.txt")
        let archive = makeArchive()
        let id = UUID()
        try archive.archive(id: id, items: [ShelfItem(url: file, origin: .userFile)])
        try archive.archive(id: id, items: [ShelfItem(url: file, origin: .userFile)])
        #expect(archive.shelves.count == 1)
    }

    @Test func shelfWithNoBookmarkableItemsIsNotArchived() throws {
        let archive = makeArchive()
        let missing = scratch.url.appendingPathComponent("does-not-exist.txt")
        #expect(try archive.archive(items: [ShelfItem(url: missing, origin: .userFile)]) == nil)
        #expect(archive.shelves.isEmpty)
    }

    @Test func restoreResolvesFilesAndCountsMissingOnes() throws {
        let kept = try scratch.makeFile(named: "kept.txt")
        let deleted = try scratch.makeFile(named: "deleted.txt")
        let archive = makeArchive()
        let shelf = try #require(
            try archive.archive(items: [
                ShelfItem(url: kept, origin: .userFile),
                ShelfItem(url: deleted, origin: .materialized),
            ]))
        try FileManager.default.removeItem(at: deleted)

        let restored = archive.restore(shelf)
        #expect(restored.items.map(\.url.lastPathComponent) == ["kept.txt"])
        #expect(restored.items.first?.origin == .userFile)
        #expect(restored.unavailableCount == 1)
    }

    @Test func restoreFollowsMovedFiles() throws {
        let original = try scratch.makeFile(named: "draft.txt")
        let archive = makeArchive()
        let shelf = try #require(try archive.archive(items: [ShelfItem(url: original, origin: .userFile)]))

        let moved = scratch.url.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: original, to: moved)

        let restored = archive.restore(shelf)
        #expect(restored.items.map(\.url.lastPathComponent) == ["final.txt"])
    }

    @Test func removeDeletesOnlyTheGivenShelf() throws {
        let file = try scratch.makeFile(named: "a.txt")
        let archive = makeArchive()
        let first = try #require(try archive.archive(items: [ShelfItem(url: file, origin: .userFile)]))
        let second = try #require(try archive.archive(items: [ShelfItem(url: file, origin: .userFile)]))
        try archive.remove(id: first.id)
        #expect(archive.shelves.map(\.id) == [second.id])
    }

    @Test func unknownFormatVersionIsRejected() throws {
        try Data(#"{"version": 99, "shelves": []}"#.utf8).write(to: archiveURL)
        #expect(throws: RecentShelfArchive.ArchiveError.self) {
            try makeArchive().load()
        }
    }
}
