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

    @Test func archivedFilesAreReportedEvenOnceGone() throws {
        let storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
        let saved = try storage.writeText("archived note")
        // A Holdall item dragged onto another shelf arrives there as a plain file, yet lives in storage.
        let dragged = try storage.writeText("dragged to another shelf")
        let archive = makeArchive()
        try archive.archive(items: [
            ShelfItem(url: saved, origin: .materialized), ShelfItem(url: dragged, origin: .userFile),
        ])

        let reloaded = makeArchive()
        try reloaded.load()
        let paths = [saved, dragged].map(ItemStorage.resolvedPath(of:))
        #expect(Set(reloaded.referencedFiles.map(ItemStorage.resolvedPath(of:))) == Set(paths))

        // The path recorded in the bookmark still counts after the file itself is gone.
        try FileManager.default.removeItem(at: saved)
        #expect(Set(reloaded.referencedFiles.map(ItemStorage.resolvedPath(of:))).contains(paths[0]))
    }

    @Test func anItemThatCantBeLocatedIsLeftOutAndTheRestStillCount() throws {
        // A bookmark with no recorded path that doesn't resolve can't be restored either, so it protects nothing;
        // it mustn't stop the other items from counting.
        let storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
        let note = try storage.writeText("still restorable")
        let archive = makeArchive()
        let saved = try #require(try archive.archive(items: [ShelfItem(url: note, origin: .materialized)]))
        let good = try #require(saved.items.first?.bookmark).base64EncodedString()
        let unreadable = Data("not a bookmark".utf8).base64EncodedString()
        let json = """
            {"version": 1, "shelves": [{"id": "\(UUID().uuidString)", "closedAt": "2026-10-20T00:00:00Z", "items": [
            {"bookmark": "\(unreadable)", "origin": "materialized", "displayName": "Lost"},
            {"bookmark": "\(good)", "origin": "materialized", "displayName": "Note"}]}]}
            """
        try Data(json.utf8).write(to: archiveURL)

        let reloaded = makeArchive()
        try reloaded.load()
        #expect(reloaded.referencedFiles.map(ItemStorage.resolvedPath(of:)) == [ItemStorage.resolvedPath(of: note)])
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

        let restored = RecentShelfArchive.resolve(shelf, policy: archive.bookmarkPolicy, mounts: true)
        #expect(restored.items.map(\.url.lastPathComponent) == ["kept.txt"])
        #expect(restored.items.first?.origin == .userFile)
        #expect(restored.unavailableCount == 1)
    }

    @Test func aShelfIsCompleteOnlyWhenEveryItemIsWithinReach() throws {
        // A link reopens a recent shelf only when nothing would be lost (ADR 0016).
        let first = try scratch.makeFile(named: "first.txt")
        let second = try scratch.makeFile(named: "second.txt")
        let archive = makeArchive()
        let shelf = try #require(
            try archive.archive(items: [
                ShelfItem(url: first, origin: .userFile), ShelfItem(url: second, origin: .userFile),
            ]))

        let whole = RecentShelfArchive.resolve(shelf, policy: archive.bookmarkPolicy, mounts: false)
        #expect(whole.isComplete)
        #expect(whole.items.count == 2)

        try FileManager.default.removeItem(at: second)
        let partial = RecentShelfArchive.resolve(shelf, policy: archive.bookmarkPolicy, mounts: false)
        #expect(!partial.isComplete)
        #expect(partial.items.count == 1)
        // Resolving leaves the archive as it was: only reopening removes a shelf from it.
        #expect(archive.shelves == [shelf])
    }

    @Test func restoreFollowsMovedFiles() throws {
        let original = try scratch.makeFile(named: "draft.txt")
        let archive = makeArchive()
        let shelf = try #require(try archive.archive(items: [ShelfItem(url: original, origin: .userFile)]))

        let moved = scratch.url.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: original, to: moved)

        let restored = RecentShelfArchive.resolve(shelf, policy: archive.bookmarkPolicy, mounts: true)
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
