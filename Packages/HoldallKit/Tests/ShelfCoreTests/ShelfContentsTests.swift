import Foundation
import Testing

@testable import ShelfCore

@Suite("ShelfContents")
struct ShelfContentsTests {
    @Test func splittingAfterUndoTransfersAccessAndBookmarksOnlyForTheMovedFiles() throws {
        let directory = try TemporaryDirectory()
        let first = ShelfItem(url: try directory.makeFile(named: "a.txt"), origin: .userFile)
        let second = ShelfItem(url: try directory.makeFile(named: "b.txt"), origin: .userFile)
        var token: SecurityScopedAccess? = SecurityScopedAccess(url: first.url)
        weak var access: SecurityScopedAccess?
        access = token
        var shelf = ShelfContents([first, second], accessTokens: [try #require(token)])
        token = nil

        shelf.remove([first.id], recordUndo: true)
        #expect(shelf.undoableURLs == [first.url])
        #expect(access != nil)
        #expect(shelf.undoRemoval() == [first])
        shelf.receiveBookmarks(ArchivedShelf.Item.bookmarks(for: shelf.items, policy: .plain))

        var split = shelf.split([first.id])
        #expect(shelf.items == [second])
        #expect(split.items == [first])
        #expect(split.bookmarks[first.id]?.url == first.url)
        #expect(shelf.bookmarks[first.id] == nil)
        #expect(shelf.undoRemoval().isEmpty)
        #expect(access != nil)
        split.close()
        #expect(access == nil)
    }

    @Test func aLateBookmarkDoesNotReplaceTheNewOneAfterAMove() throws {
        let directory = try TemporaryDirectory()
        let first = ShelfItem(
            url: try directory.makeFile(named: "a.webloc"), origin: .materialized, linkKey: "https://example.com")
        var shelf = ShelfContents([first])
        let old = ArchivedShelf.Item.bookmarks(for: [first], policy: .plain)
        shelf.receiveBookmarks(old)
        let destination = directory.url.appendingPathComponent("b.webloc")
        try FileManager.default.moveItem(at: first.url, to: destination)
        let moved = shelf.replace([(first.id, destination, .userFile)])
        shelf.receiveBookmarks(ArchivedShelf.Item.bookmarks(for: moved, policy: .plain))
        shelf.receiveBookmarks(old)
        #expect(shelf.bookmarks[first.id]?.url == destination)
        #expect(moved.first?.origin == .userFile)
        #expect(moved.first?.url == destination)
        #expect(shelf.add([first]).repeated == [first.id])
    }

    @Test func aRoundTripDoesNotMakeAnEarlierBookmarkCurrentAgain() throws {
        let directory = try TemporaryDirectory()
        let first = ShelfItem(url: try directory.makeFile(named: "a.txt"), origin: .userFile)
        var shelf = ShelfContents([first])
        let pending = ArchivedShelf.Item.bookmarks(for: shelf.items, policy: .plain)
        let elsewhere = directory.url.appendingPathComponent("b.txt")
        try FileManager.default.moveItem(at: first.url, to: elsewhere)
        _ = shelf.replace([(first.id, elsewhere, .userFile)])
        // Model a cross-volume return trip: the same path now points to a different file.
        try FileManager.default.copyItem(at: elsewhere, to: first.url)
        try FileManager.default.removeItem(at: elsewhere)
        _ = shelf.replace([(first.id, first.url, .userFile)])
        shelf.receiveBookmarks(pending)
        let archive = RecentShelfArchive(fileURL: directory.url.appendingPathComponent("recent.json"), policy: .plain)
        let saved = try #require(try archive.archive(items: shelf.items, known: shelf.bookmarks))
        // Finder renames it after close. Only a bookmark of the returned file follows that rename.
        let renamed = directory.url.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: first.url, to: renamed)
        let restored = RecentShelfArchive.resolve(saved, policy: .plain, mounts: false)
        #expect(restored.items.map(\.url.lastPathComponent) == ["final.txt"])
    }

    /// A shelf closed before a moved file's new bookmark is made, when none can be: it must not leave Recent.
    @Test func closingAfterAMoveThatCannotBeBookmarkedKeepsTheItem() throws {
        let directory = try TemporaryDirectory()
        let item = ShelfItem(url: try directory.makeFile(named: "a.txt"), origin: .userFile)
        var shelf = ShelfContents([item])
        shelf.receiveBookmarks(ArchivedShelf.Item.bookmarks(for: [item], policy: .plain))
        _ = shelf.replace([
            (item.id, URL(fileURLWithPath: "/Volumes/Gone-\(UUID().uuidString)/a.txt"), .userFile)
        ])

        let archive = RecentShelfArchive(
            fileURL: directory.url.appendingPathComponent("shelves.json"), policy: .plain)
        let saved = try archive.archive(items: shelf.items, known: shelf.bookmarks)
        #expect(saved?.items.map(\.id) == [item.id])
    }

    /// A shelf in Recent whose one file moved where it couldn't be bookmarked: its old bookmark stands in.
    private struct Moved {
        let home: TemporaryDirectory
        let away: TemporaryDirectory
        let archive: RecentShelfArchive
        let item: ShelfItem
        var oldPlace: URL { home.url.appendingPathComponent("a.txt") }
        let closed: ArchivedShelf

        init(alongside others: [ShelfItem] = []) throws {
            home = try TemporaryDirectory()
            away = try TemporaryDirectory()
            archive = RecentShelfArchive(
                fileURL: home.url.appendingPathComponent("shelves.json"), policy: .plain)
            let old = ShelfItem(url: try home.makeFile(named: "a.txt"), origin: .userFile)
            let known = ArchivedShelf.Item.bookmarks(for: [old], policy: .plain)
            let place = away.url.appendingPathComponent("a.txt")
            try FileManager.default.moveItem(at: old.url, to: place)
            let moved = ShelfItem(id: old.id, url: place, origin: .userFile)
            item = moved
            let archive = archive
            closed = try #require(
                try away.whileOutOfReach { try archive.archive(items: others + [moved], known: known) })
        }

        func reopen(_ shelf: ArchivedShelf) -> ShelfContents {
            ShelfContents(restoring: RecentShelfArchive.resolve(shelf, policy: .plain, mounts: false))
        }
    }

    /// Reopened, then closed while a bookmark still can't be made: the one it came back with is all it has.
    @Test func closingAReopenedShelfKeepsAnItemWhoseBookmarkStandsIn() throws {
        let recent = try Moved()
        let shelf = recent.reopen(recent.closed)
        #expect(shelf.items.map(\.id) == [recent.item.id])
        let again = try recent.away.whileOutOfReach {
            try recent.archive.archive(items: shelf.items, known: shelf.bookmarks)
        }
        #expect(again?.items.map(\.id) == [recent.item.id])
    }

    @Test(arguments: [false, true])
    func reopeningWhileAwayKeepsOnlyTheMissingMoveForRetry(alongsideAnotherFile: Bool) throws {
        let scratch = try TemporaryDirectory()
        let other = ShelfItem(url: try scratch.makeFile(named: "other.txt"), origin: .userFile)
        let recent = try Moved(alongside: alongsideAnotherFile ? [other] : [])
        // The old location is occupied by another file, so the fallback cannot be trusted yet.
        _ = try recent.home.makeFile(named: "a.txt", contents: "unrelated")
        let opened = RecentShelfArchive.resolve(recent.closed, policy: .plain, mounts: false)
        #expect(opened.items.map(\.id) == (alongsideAnotherFile ? [other.id] : []))
        #expect(opened.isOutOfReach == !alongsideAnotherFile)
        try recent.archive.didRestore(recent.closed, opened)
        if alongsideAnotherFile {
            // Closing the opened portion cannot overwrite the unresolved one.
            try recent.archive.archive(id: recent.closed.id, items: opened.items, known: opened.bookmarks)
        }
        try recent.archive.load()
        let waiting = try #require(recent.archive.shelves.first { $0.items.first?.id == recent.item.id })
        #expect(waiting.items.count == 1)
        try FileManager.default.removeItem(at: recent.oldPlace)
        #expect(recent.reopen(waiting).items.map(\.id) == [recent.item.id])
    }

    @Test func undoThenSplitKeepsAFallbackBookmarkWhenTheDriveGoesAway() throws {
        let recent = try Moved()
        var shelf = recent.reopen(recent.closed)
        let id = recent.item.id
        let saved = try recent.away.whileOutOfReach {
            shelf.remove([id], recordUndo: true)
            #expect(shelf.undoRemoval().map(\.id) == [id])
            let split = shelf.split([id])
            return try recent.archive.archive(items: split.items, known: split.bookmarks)
        }
        let closed = try #require(saved)
        #expect(recent.reopen(closed).items.map(\.id) == [id])
    }

    @Test func reopeningPreservesBothFilesAcceptedByPathBeforeTheirLinkAddressWasKnown() throws {
        let scratch = try TemporaryDirectory()
        let storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
        let link = try #require(URL(string: "https://example.com"))
        // The identification deadline expired. Both paths were accepted, without a link key.
        let files = try ["First", "Second"].map {
            ShelfItem(url: try storage.writeWebLink(link, title: $0), origin: .userFile)
        }
        let archive = RecentShelfArchive(fileURL: scratch.url.appendingPathComponent("recent.json"), policy: .plain)
        let saved = try #require(try archive.archive(items: ShelfContents(files).items))
        let restored = RecentShelfArchive.resolve(saved, policy: .plain, mounts: false)
        #expect(restored.items.map(\.linkKey) == [LinkIdentity.key(for: link), LinkIdentity.key(for: link)])
        var opened = ShelfContents(restoring: restored)
        #expect(opened.items.map(\.id) == files.map(\.id))
        #expect(Set(opened.bookmarks.keys) == Set(files.map(\.id)))
        opened.remove([files[0].id], recordUndo: true)
        #expect(opened.undoRemoval().map(\.id) == [files[0].id])
        let split = opened.split([files[0].id])
        #expect(opened.links[LinkIdentity.key(for: link)] == files[1].id)
        #expect(split.links[LinkIdentity.key(for: link)] == files[0].id)
    }

    @Test func aDuplicateLeftOutOnReopeningTakesNoOtherItemsBookmarkWithIt() throws {
        let scratch = try TemporaryDirectory()
        let file = try scratch.makeFile(named: "twice.txt")
        let recent = try Moved(alongside: [file, file].map { ShelfItem(url: $0, origin: .userFile) })
        let shelf = recent.reopen(recent.closed)
        #expect(shelf.items.count == 2)
        let again = try recent.away.whileOutOfReach {
            try recent.archive.archive(items: shelf.items, known: shelf.bookmarks)
        }
        #expect(again?.items.count == 2)
    }

    @Test func anUnrelatedFileCreatedAtTheOldPathIsNotTheMovedItem() throws {
        let recent = try Moved()
        let other = try recent.home.makeFile(named: "a.txt", contents: "another file")
        // Copies and files created in rapid succession can have the exact same creation date.
        let created = try #require(try recent.item.url.resourceValues(forKeys: [.creationDateKey]).creationDate)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: other.path)
        let restored = RecentShelfArchive.resolve(recent.closed, policy: .plain, mounts: false)
        #expect(restored.items.isEmpty)
        #expect(restored.unavailableCount == 1)
    }

    @Test func aFilePutBackInFinderIsStillTheItemButAnotherInItsPlaceIsNot() throws {
        let recent = try Moved()
        try FileManager.default.moveItem(at: recent.item.url, to: recent.oldPlace)
        #expect(recent.reopen(recent.closed).items.map(\.id) == [recent.item.id])
        // By way of a drive that keeps dates to the second, or two.
        let created = try #require(
            try URL(fileURLWithPath: recent.oldPlace.path).resourceValues(forKeys: [.creationDateKey]).creationDate)
        let rounded = Date(timeIntervalSinceReferenceDate: created.timeIntervalSinceReferenceDate.rounded(.down) - 1)
        try FileManager.default.setAttributes([.creationDate: rounded], ofItemAtPath: recent.oldPlace.path)
        #expect(recent.reopen(recent.closed).items.map(\.id) == [recent.item.id])

        try FileManager.default.removeItem(at: recent.oldPlace)
        let another = try recent.home.makeFile(named: "a.txt", contents: "another")
        try FileManager.default.setAttributes([.creationDate: created + 60], ofItemAtPath: another.path)
        #expect(recent.reopen(recent.closed).items.isEmpty)
    }

    @Test func anItemMovedBackAfterReopeningIsSavedWhereItIs() throws {
        let recent = try Moved()
        var shelf = recent.reopen(recent.closed)
        try FileManager.default.moveItem(at: recent.item.url, to: recent.oldPlace)
        // Spelled as bookmarks spell it (`/private/var`), so it is the very place the old one records.
        let path = try #require(try recent.oldPlace.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        _ = shelf.replace([(recent.item.id, URL(fileURLWithPath: path), .userFile)])
        let again = try #require(try recent.archive.archive(items: shelf.items, known: shelf.bookmarks))
        #expect(again.items.first?.movedTo == nil)
        #expect(recent.reopen(again).items.map(\.id) == [recent.item.id])
    }

    /// A file replaced where it was leaves its bookmark out of date, with nowhere else recorded.
    @Test func closingAReopenedShelfKeepsAnItemWhoseBookmarkIsOutOfDate() throws {
        let scratch = try TemporaryDirectory()
        let saves = try TemporaryDirectory()
        let item = ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)
        let archive = RecentShelfArchive(fileURL: saves.url.appendingPathComponent("shelves.json"), policy: .plain)
        let closed = try #require(try archive.archive(items: [item]))
        try FileManager.default.removeItem(at: item.url)
        _ = try scratch.makeFile(named: "a.txt", contents: "replaced")

        let shelf = ShelfContents(restoring: RecentShelfArchive.resolve(closed, policy: .plain, mounts: false))
        #expect(shelf.items.map(\.id) == [item.id])
        let again = try scratch.whileOutOfReach { try archive.archive(items: shelf.items, known: shelf.bookmarks) }
        let saved = try #require(again)
        let reopened = RecentShelfArchive.resolve(saved, policy: .plain, mounts: false)
        #expect(reopened.items.map(\.id) == [item.id])
    }
}
