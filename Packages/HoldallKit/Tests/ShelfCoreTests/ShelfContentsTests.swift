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

    @Test func moveDiscardsTheOldBookmarkEvenIfItArrivesLateAndKeepsLinkIdentity() throws {
        let directory = try TemporaryDirectory()
        let first = ShelfItem(
            url: try directory.makeFile(named: "a.webloc"), origin: .materialized, linkKey: "https://example.com")
        var shelf = ShelfContents([first])
        let old = ArchivedShelf.Item.bookmarks(for: [first], policy: .plain)
        shelf.receiveBookmarks(old)
        let destination = directory.url.appendingPathComponent("b.webloc")
        try FileManager.default.moveItem(at: first.url, to: destination)
        let moved = shelf.replace([(first.id, destination, .userFile)])
        shelf.receiveBookmarks(old)
        #expect(shelf.bookmarks.isEmpty)
        #expect(moved.first?.origin == .userFile)
        #expect(moved.first?.url == destination)
        #expect(shelf.add([first]).repeated == [first.id])
    }
}
