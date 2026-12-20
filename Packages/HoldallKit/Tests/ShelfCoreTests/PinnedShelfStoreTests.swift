import Foundation
import Testing

@testable import ShelfCore

@Suite("PinnedShelfStore")
struct PinnedShelfStoreTests {
    let scratch: TemporaryDirectory
    let storeURL: URL

    init() throws {
        scratch = try TemporaryDirectory()
        storeURL = scratch.url.appendingPathComponent("PinnedShelves.json")
    }

    private func makeStore() -> PinnedShelfStore {
        PinnedShelfStore(fileURL: storeURL, policy: .plain)
    }

    private func reloaded() throws -> PinnedShelfStore {
        let store = makeStore()
        try store.load()
        return store
    }

    @Test func missingFileLoadsAsEmpty() throws {
        #expect(try reloaded().shelves.isEmpty)
    }

    @Test func aPinnedShelfSurvivesAReloadWithEverythingAboutIt() throws {
        let file = try scratch.makeFile(named: "invoice.pdf")
        let store = makeStore()
        let id = UUID()
        let placement = PinnedShelf.Placement(x: -151, y: 371, dockedEdge: .left)
        let saved = try store.save(
            id: id, label: ShelfLabel(name: "Invoices", color: .green),
            items: [ShelfItem(url: file, origin: .userFile)],
            placement: placement, isOpen: true
        ).shelf

        let shelf = try #require(try reloaded().shelves.first)
        #expect(shelf == saved)
        #expect(shelf.id == id)
        #expect(shelf.label == ShelfLabel(name: "Invoices", color: .green))
        #expect(shelf.placement == placement)
        #expect(shelf.isOpen)
        #expect(shelf.items.map(\.displayName) == ["invoice.pdf"])
    }

    @Test func anEmptyShelfCanBePinned() throws {
        // A pinned shelf is a place to drop things, even with nothing on it yet.
        let store = makeStore()
        try store.save(id: UUID(), label: ShelfLabel(name: "To Upload"), items: [], placement: nil, isOpen: true)
        #expect(try reloaded().shelves.map(\.label.name) == ["To Upload"])
    }

    @Test func savingAShelfThatDidNotChangeWritesNothing() throws {
        let items = [ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)]
        let store = makeStore()
        let id = UUID()
        // Each write replaces the file with a new one.
        func fileNumber() throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: storeURL.path)[.systemFileNumber] as? Int
        }
        func save(isOpen: Bool) throws {
            try store.save(id: id, label: ShelfLabel(name: "Kept"), items: items, placement: nil, isOpen: isOpen)
        }
        try save(isOpen: true)
        let first = try #require(try fileNumber())
        try save(isOpen: true)
        #expect(try fileNumber() == first)
        try save(isOpen: false)
        #expect(try fileNumber() != first)
        #expect(try reloaded().shelves == store.shelves)
    }

    @Test func savingAgainUpdatesTheShelfInPlace() throws {
        let a = try scratch.makeFile(named: "a.txt")
        let b = try scratch.makeFile(named: "b.txt")
        let store = makeStore()
        let first = UUID()
        let second = UUID()
        try store.save(id: first, label: ShelfLabel(), items: [], placement: nil, isOpen: true)
        try store.save(id: second, label: ShelfLabel(), items: [], placement: nil, isOpen: true)
        try store.save(
            id: first, label: ShelfLabel(name: "Renamed"),
            items: [ShelfItem(url: a, origin: .userFile), ShelfItem(url: b, origin: .userFile)], placement: nil,
            isOpen: true)

        let shelves = try reloaded().shelves
        #expect(shelves.map(\.id) == [first, second])
        #expect(shelves.first?.label.name == "Renamed")
        #expect(shelves.first?.items.count == 2)
    }

    @Test func hidingKeepsEverythingElse() throws {
        let file = try scratch.makeFile(named: "kept.txt")
        let store = makeStore()
        let id = UUID()
        try store.save(
            id: id, label: ShelfLabel(name: "Kept"), items: [ShelfItem(url: file, origin: .userFile)], placement: nil,
            isOpen: true)
        try store.save(
            id: id, label: ShelfLabel(name: "Kept"), items: [ShelfItem(url: file, origin: .userFile)], placement: nil,
            isOpen: false)

        let shelf = try #require(try reloaded().shelf(id: id))
        #expect(!shelf.isOpen)
        #expect(shelf.label.name == "Kept")
        #expect(shelf.items.count == 1)
    }

    @Test func unpinningRemovesTheShelf() throws {
        let store = makeStore()
        let id = UUID()
        try store.save(id: id, label: ShelfLabel(), items: [], placement: nil, isOpen: true)
        try store.remove(id: id)
        #expect(try reloaded().shelves.isEmpty)
    }

    @Test func pinnedFilesAreReportedEvenWhileHiddenAndOnceGone() throws {
        let storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
        let note = try storage.writeText("pinned note")
        let store = makeStore()
        let id = UUID()
        try store.save(
            id: id, label: ShelfLabel(), items: [ShelfItem(url: note, origin: .materialized)], placement: nil,
            isOpen: false)

        let store2 = try reloaded()
        let path = ItemStorage.resolvedPath(of: note)
        #expect(store2.referencedFiles.map(ItemStorage.resolvedPath(of:)) == [path])
        try FileManager.default.removeItem(at: note)
        #expect(store2.referencedFiles.map(ItemStorage.resolvedPath(of:)) == [path])
    }

    @Test func restoringBringsBackTheFilesThatAreStillThere() throws {
        let kept = try scratch.makeFile(named: "kept.txt")
        let gone = try scratch.makeFile(named: "gone.txt")
        let store = makeStore()
        let id = UUID()
        let shelf = try store.save(
            id: id, label: ShelfLabel(),
            items: [ShelfItem(url: kept, origin: .userFile), ShelfItem(url: gone, origin: .userFile)], placement: nil,
            isOpen: false
        ).shelf
        try FileManager.default.removeItem(at: gone)

        let restored = store.restore(shelf)
        #expect(restored.items.map(\.url.lastPathComponent) == ["kept.txt"])
        #expect(restored.unavailableCount == 1)
    }

    @Test func savingAgainKeepsEachItemsBookmark() throws {
        // A file reachable only through its bookmark (restored from a pinned shelf) may not be bookmarkable
        // again once access ends; the bookmark made when it was pinned still finds it.
        let file = try scratch.makeFile(named: "kept.txt")
        let store = makeStore()
        let id = UUID()
        let item = ShelfItem(url: file, origin: .userFile)
        let first = try store.save(id: id, label: ShelfLabel(), items: [item], placement: nil, isOpen: true).shelf
        // Gone for now: a new bookmark can't be made, but the item is still the same one.
        try FileManager.default.removeItem(at: file)
        let second = try store.save(
            id: id, label: ShelfLabel(name: "Renamed"), items: [item], placement: nil, isOpen: true
        ).shelf
        #expect(second.items == first.items)
    }

    @Test func aRenamedFileKeepsItsBookmarkAndTakesItsNewName() throws {
        let file = try scratch.makeFile(named: "draft.txt")
        let store = makeStore()
        let id = UUID()
        let item = ShelfItem(url: file, origin: .userFile)
        let first = try store.save(id: id, label: ShelfLabel(), items: [item], placement: nil, isOpen: true).shelf
        let renamed = scratch.url.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: file, to: renamed)

        let second = try store.save(
            id: id, label: ShelfLabel(), items: [ShelfItem(id: item.id, url: renamed, origin: .userFile)],
            placement: nil, isOpen: true
        ).shelf
        #expect(second.items.map(\.bookmark) == first.items.map(\.bookmark))
        #expect(second.items.map(\.displayName) == ["final.txt"])
    }

    @Test(arguments: [false, true], [ShelfItem.Origin.userFile, .materialized])
    func movingToAnotherVolumeKeepsTheDestination(bookmarkedAhead: Bool, origin: ShelfItem.Origin) throws {
        let store = makeStore()
        let id = UUID()
        let source = ShelfItem(url: try scratch.makeFile(named: "note.txt"), origin: origin)
        try store.save(id: id, label: ShelfLabel(), items: [source], placement: nil, isOpen: true)

        let original = ArchivedShelf.Item.bookmarks(for: [source], policy: .plain)
        // Across volumes a move copies and deletes: the old bookmark can't follow the file by identity.
        let folder = try TemporaryDirectory()
        let destination = folder.url.appendingPathComponent("note.txt")
        try FileManager.default.copyItem(at: source.url, to: destination)
        try FileManager.default.removeItem(at: source.url)
        let moved = ShelfItem(id: source.id, url: destination, origin: .userFile)
        let known = bookmarkedAhead ? ArchivedShelf.Item.bookmarks(for: [moved], policy: .plain) : original
        try store.save(id: id, label: ShelfLabel(), items: [moved], placement: nil, isOpen: false, known: known)

        let reopened = try reloaded()
        let pinned = try #require(reopened.shelf(id: id))
        let restored = try #require(reopened.restore(pinned).items.first)
        #expect(restored.url.standardizedFileURL == destination.standardizedFileURL)
        #expect(restored.origin == .userFile)
    }

    @Test func aMovedFileThatCannotBeBookmarkedNowKeepsItsOldBookmark() throws {
        let store = makeStore()
        let id = UUID()
        let source = ShelfItem(url: try scratch.makeFile(named: "note.txt"), origin: .materialized)
        let first = try store.save(id: id, label: ShelfLabel(), items: [source], placement: nil, isOpen: true).shelf
        // Moved to a drive (copied and deleted) that went away before the new bookmark was made.
        try FileManager.default.removeItem(at: source.url)
        let moved = ShelfItem(
            id: source.id, url: URL(fileURLWithPath: "/Volumes/Gone-\(UUID().uuidString)/note.txt"), origin: .userFile)

        let saved = try store.save(id: id, label: ShelfLabel(), items: [moved], placement: nil, isOpen: true)
        #expect(saved.unsaved.isEmpty)
        #expect(saved.shelf.items.map(\.bookmark) == first.items.map(\.bookmark))
        #expect(saved.shelf.items.map(\.origin) == [.userFile])

        // Moved back beside its old place, and still not bookmarked: saving it again must not forget it moved.
        let back = ShelfItem(
            id: source.id, url: scratch.url.appendingPathComponent("note 2.txt"), origin: .userFile)
        try store.save(id: id, label: ShelfLabel(), items: [back], placement: nil, isOpen: true)
        // Another file takes the old place: it isn't the item, which stays pinned, out of reach.
        let another = try scratch.makeFile(named: "note.txt", contents: "another")
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: another.path)
        let reopened = try reloaded()
        let restored = reopened.restore(try #require(reopened.shelf(id: id)))
        #expect(restored.items.isEmpty)
        #expect(restored.unavailableCount == 1)
    }

    @Test func anOldBookmarkStandingInFollowsItsFileAndIsReplacedOnceItCanBe() throws {
        let store = makeStore()
        let id = UUID()
        let first = ShelfItem(url: try scratch.makeFile(named: "note.txt"), origin: .userFile)
        let known = ArchivedShelf.Item.bookmarks(for: [first], policy: .plain)
        // Saved at a second place, whose bookmark is the newer one; then moved on, where none can be made.
        let second = try TemporaryDirectory()
        let copy = second.url.appendingPathComponent("note.txt")
        try FileManager.default.copyItem(at: first.url, to: copy)
        try FileManager.default.removeItem(at: first.url)
        try store.save(
            id: id, label: ShelfLabel(), items: [ShelfItem(id: first.id, url: copy, origin: .userFile)],
            placement: nil, isOpen: true, known: known)
        let third = try TemporaryDirectory()
        let final = third.url.appendingPathComponent("note.txt")
        try FileManager.default.moveItem(at: copy, to: final)
        let moved = ShelfItem(id: first.id, url: final, origin: .userFile)
        _ = try third.whileOutOfReach {
            try store.save(id: id, label: ShelfLabel(), items: [moved], placement: nil, isOpen: true, known: known)
        }
        // Renamed in Finder since: the bookmark follows it there too.
        let renamed = third.url.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: final, to: renamed)

        let reopened = try reloaded()
        let restored = reopened.restore(try #require(reopened.shelf(id: id)))
        #expect(restored.items.map(\.url.standardizedFileURL) == [renamed.standardizedFileURL])
        // Within reach again: a bookmark of its own, so a file put where it was can't be taken for it.
        #expect(restored.refreshedItems.map(\.movedTo) == [nil])
    }

    @Test func aSecondMoveCanUseANewerBookmarkThanTheLastPinSave() throws {
        let store = makeStore()
        let id = UUID()
        let original = ShelfItem(url: try scratch.makeFile(named: "first.txt"), origin: .userFile)
        var contents = ShelfContents([original])
        try store.save(id: id, label: ShelfLabel(), items: contents.items, placement: nil, isOpen: true)

        let destination = try TemporaryDirectory()
        let copy = destination.url.appendingPathComponent("copy.txt")
        try FileManager.default.copyItem(at: original.url, to: copy)
        try FileManager.default.removeItem(at: original.url)
        _ = contents.replace([(original.id, copy, .userFile)])
        contents.receiveBookmarks(ArchivedShelf.Item.bookmarks(for: contents.items, policy: .plain))
        // Moved again before the pin saved. Only the intermediate bookmark can follow the second move.
        let final = destination.url.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: copy, to: final)
        _ = contents.replace([(original.id, final, .userFile)])
        let saved = try destination.whileOutOfReach {
            try store.save(
                id: id, label: ShelfLabel(), items: contents.items, placement: nil, isOpen: false,
                known: contents.bookmarks)
        }
        #expect(store.restore(saved.shelf).items.map(\.url.lastPathComponent) == ["final.txt"])
    }

    @Test func aShownShelfKeepsItsItemsIdentity() throws {
        let file = try scratch.makeFile(named: "a.txt")
        let store = makeStore()
        let item = ShelfItem(url: file, origin: .userFile)
        let shelf = try store.save(id: UUID(), label: ShelfLabel(), items: [item], placement: nil, isOpen: false).shelf
        #expect(try reloaded().restore(shelf).items.map(\.id) == [item.id])
    }

    @Test func itemsOnADriveThatIsntMountedStayPinned() throws {
        let kept = try scratch.makeFile(named: "kept.txt")
        let away = try scratch.makeFile(named: "away.txt")
        let store = makeStore()
        let id = UUID()
        let shelf = try store.save(
            id: id, label: ShelfLabel(),
            items: [ShelfItem(url: kept, origin: .userFile), ShelfItem(url: away, origin: .userFile)], placement: nil,
            isOpen: false
        ).shelf
        try FileManager.default.removeItem(at: away)
        // Out of reach (its drive isn't mounted, or access was refused): kept.
        let restored = store.restore(shelf)
        #expect(restored.items.map(\.url.lastPathComponent) == ["kept.txt"])

        try store.save(id: id, label: ShelfLabel(), items: restored.items, placement: nil, isOpen: true)
        try Data("back".utf8).write(to: away)
        let again = try #require(try reloaded().shelf(id: id))
        #expect(store.restore(again).items.map(\.url.lastPathComponent).sorted() == ["away.txt", "kept.txt"])
    }

    @Test func unavailableItemsCanBeForgotten() throws {
        let kept = try scratch.makeFile(named: "kept.txt")
        let gone = try scratch.makeFile(named: "gone.txt")
        let store = makeStore()
        let id = UUID()
        let shelf = try store.save(
            id: id, label: ShelfLabel(),
            items: [ShelfItem(url: kept, origin: .userFile), ShelfItem(url: gone, origin: .userFile)], placement: nil,
            isOpen: false
        ).shelf
        try FileManager.default.removeItem(at: gone)
        let restored = store.restore(shelf)
        #expect(store.unavailableCount(id: id) == 1)

        try store.forgetUnavailableItems(id: id)
        try store.save(id: id, label: ShelfLabel(), items: restored.items, placement: nil, isOpen: true)
        #expect(try reloaded().shelf(id: id)?.items.map(\.displayName) == ["kept.txt"])
        #expect(store.unavailableCount(id: id) == 0)
    }

    @Test func anUnavailableItemKeepsItsPlace() throws {
        let files = try ["a.txt", "b.txt", "c.txt"].map { try scratch.makeFile(named: $0) }
        let store = makeStore()
        let id = UUID()
        let shelf = try store.save(
            id: id, label: ShelfLabel(), items: files.map { ShelfItem(url: $0, origin: .userFile) }, placement: nil,
            isOpen: false
        ).shelf
        try FileManager.default.removeItem(at: files[0])
        let restored = store.restore(shelf)
        try store.save(id: id, label: ShelfLabel(), items: restored.items, placement: nil, isOpen: true)
        #expect(try reloaded().shelf(id: id)?.items.map(\.displayName) == ["a.txt", "b.txt", "c.txt"])
    }

    @Test func anUnavailableItemStaysBeforeTheItemsThatFollowedIt() throws {
        let files = try ["a.txt", "u.txt", "b.txt"].map { try scratch.makeFile(named: $0) }
        let store = makeStore()
        let id = UUID()
        let shelf = try store.save(
            id: id, label: ShelfLabel(), items: files.map { ShelfItem(url: $0, origin: .userFile) }, placement: nil,
            isOpen: false
        ).shelf
        try FileManager.default.removeItem(at: files[1])
        let restored = store.restore(shelf)
        // The user removed a.txt; u.txt still belongs before b.txt.
        try store.save(
            id: id, label: ShelfLabel(), items: Array(restored.items.dropFirst()), placement: nil, isOpen: true)
        #expect(try reloaded().shelf(id: id)?.items.map(\.displayName) == ["u.txt", "b.txt"])
    }

    @Test func unpinningAndPinningAgainKeepsUnavailableItems() throws {
        let kept = try scratch.makeFile(named: "kept.txt")
        let away = try scratch.makeFile(named: "away.txt")
        let store = makeStore()
        let id = UUID()
        let shelf = try store.save(
            id: id, label: ShelfLabel(),
            items: [ShelfItem(url: kept, origin: .userFile), ShelfItem(url: away, origin: .userFile)], placement: nil,
            isOpen: false
        ).shelf
        try FileManager.default.removeItem(at: away)
        let restored = store.restore(shelf)
        try store.remove(id: id)
        try store.save(id: id, label: ShelfLabel(), items: restored.items, placement: nil, isOpen: true)
        #expect(try reloaded().shelf(id: id)?.items.map(\.displayName) == ["kept.txt", "away.txt"])
        #expect(store.unavailableCount(id: id) == 1)
    }

    @Test func unpinningAndPinningAgainKeepsSavedBookmarks() throws {
        // An item findable only through the bookmark saved when it was pinned (renamed since, the shelf still
        // holding its old address) must survive an unpin and a pin again.
        let file = try scratch.makeFile(named: "report.txt")
        let store = makeStore()
        let id = UUID()
        let item = ShelfItem(url: file, origin: .userFile)
        try store.save(id: id, label: ShelfLabel(), items: [item], placement: nil, isOpen: true)
        try FileManager.default.moveItem(at: file, to: scratch.url.appendingPathComponent("renamed.txt"))
        try store.remove(id: id)

        let repinned = try store.save(id: id, label: ShelfLabel(), items: [item], placement: nil, isOpen: true)
        #expect(repinned.unsaved.isEmpty)
        #expect(repinned.shelf.items.count == 1)
    }

    @Test func anUnavailableItemBackOnTheShelfIsNoLongerCounted() throws {
        let file = try scratch.makeFile(named: "file.txt")
        let store = makeStore()
        let id = UUID()
        let shelf = try store.save(
            id: id, label: ShelfLabel(), items: [ShelfItem(url: file, origin: .userFile)], placement: nil,
            isOpen: false
        ).shelf
        try FileManager.default.removeItem(at: file)
        _ = store.restore(shelf)
        try Data("back".utf8).write(to: file)
        // Dropped again as a new item, then removed by the user: it doesn't come back.
        try store.save(
            id: id, label: ShelfLabel(), items: [ShelfItem(url: file, origin: .userFile)], placement: nil, isOpen: true)
        #expect(store.unavailableCount(id: id) == 0)
        try store.save(id: id, label: ShelfLabel(), items: [], placement: nil, isOpen: true)
        #expect(try reloaded().shelf(id: id)?.items.isEmpty == true)
    }

    @Test func itemsArrivingAfterAShelfIsHiddenJoinIt() throws {
        let first = try scratch.makeFile(named: "first.txt")
        let late = try scratch.makeFile(named: "late.txt")
        let store = makeStore()
        let id = UUID()
        try store.save(
            id: id, label: ShelfLabel(name: "Kept"), items: [ShelfItem(url: first, origin: .userFile)],
            placement: nil, isOpen: false)
        let unsaved = try store.add([ShelfItem(url: late, origin: .userFile)], toShelf: id)
        #expect(unsaved.isEmpty)
        let shelf = try #require(try reloaded().shelf(id: id))
        #expect(shelf.items.map(\.displayName) == ["first.txt", "late.txt"])
        #expect(shelf.label.name == "Kept")
        #expect(!shelf.isOpen)
    }

    @Test func itemsArrivingForAnUnpinnedShelfDontPinItAgain() throws {
        let late = try scratch.makeFile(named: "late.txt")
        let store = makeStore()
        let item = ShelfItem(url: late, origin: .userFile)
        #expect(try store.add([item], toShelf: UUID()) == [item])
        #expect(try reloaded().shelves.isEmpty)
    }

    @Test func anItemBackInReachIsNotKeptTwice() throws {
        let file = try scratch.makeFile(named: "file.txt")
        let store = makeStore()
        let id = UUID()
        let shelf = try store.save(
            id: id, label: ShelfLabel(), items: [ShelfItem(url: file, origin: .userFile)], placement: nil,
            isOpen: false
        ).shelf
        try FileManager.default.removeItem(at: file)
        _ = store.restore(shelf)
        try Data("back".utf8).write(to: file)
        // Its drive came back and the same file was dropped again, as a new item.
        try store.save(
            id: id, label: ShelfLabel(), items: [ShelfItem(url: file, origin: .userFile)], placement: nil, isOpen: true)
        #expect(try reloaded().shelf(id: id)?.items.count == 1)
    }

    @Test func aFailedWriteChangesNothing() throws {
        // Its folder can't be made: a file is in the way.
        let blocker = try scratch.makeFile(named: "blocker")
        let store = PinnedShelfStore(fileURL: blocker.appendingPathComponent("PinnedShelves.json"), policy: .plain)
        #expect(throws: (any Error).self) {
            try store.save(id: UUID(), label: ShelfLabel(), items: [], placement: nil, isOpen: true)
        }
        #expect(store.shelves.isEmpty)
    }

    @Test func reportsItemsThatCouldNotBeSaved() throws {
        let store = makeStore()
        let missing = ShelfItem(url: scratch.url.appendingPathComponent("never-existed.txt"), origin: .userFile)
        let result = try store.save(id: UUID(), label: ShelfLabel(), items: [missing], placement: nil, isOpen: true)
        #expect(result.unsaved == [missing])
    }

    @Test func aFileFromANewerVersionIsNotRead() throws {
        try Data(#"{"version": 2, "shelves": []}"#.utf8).write(to: storeURL)
        #expect(throws: PinnedShelfStore.StoreError.unsupportedVersion(2)) { try makeStore().load() }
    }

    @Test func aColorOrEdgeFromANewerVersionIsDroppedNotFatal() throws {
        let json = """
            {"version": 1, "shelves": [{"id": "\(UUID().uuidString)", "isOpen": true, "items": [],
            "label": {"name": "Later", "color": "teal"}, "placement": {"x": 10, "y": 20, "dockedEdge": "top"}}]}
            """
        try Data(json.utf8).write(to: storeURL)
        let shelf = try #require(try reloaded().shelves.first)
        #expect(shelf.label == ShelfLabel(name: "Later"))
        #expect(shelf.placement == PinnedShelf.Placement(x: 10, y: 20, dockedEdge: nil))
    }

    // MARK: Bookmarks made ahead

    @Test func preparedPinCanSaveAFallbackButCannotReadItsDestinationOrLoseANewItem() throws {
        let store = makeStore()
        let id = UUID()
        let item = ShelfItem(url: try scratch.makeFile(named: "source.txt"), origin: .userFile)
        var contents = ShelfContents([item])
        contents.receiveBookmarks(ArchivedShelf.Item.bookmarks(for: contents.items, policy: .plain))
        let moved = scratch.url.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: item.url, to: moved)
        _ = contents.replace([(item.id, moved, .userFile)])
        // The destination is readable, but preparation has not finished. The pin must use the fallback.
        let saved = try store.save(
            id: id, label: ShelfLabel(), items: contents.items, placement: nil, isOpen: true,
            known: contents.bookmarks, preparedOnly: true)
        #expect(saved.shelf.items.first?.movedTo == moved.path)

        let new = ShelfItem(url: try scratch.makeFile(named: "new.txt"), origin: .userFile)
        let refusal = #expect(throws: ItemBookmark.NotPrepared.self) {
            try store.save(
                id: id, label: ShelfLabel(), items: contents.items + [new], placement: nil, isOpen: false,
                known: contents.bookmarks, preparedOnly: true)
        }
        #expect(refusal?.items == [new.id])
        #expect(try reloaded().shelf(id: id) == saved.shelf)
    }

    @Test func autosaveKeepsPreparedChangesWithoutForgettingAnUnavailablePin() throws {
        let store = makeStore()
        let id = UUID()
        let old = ShelfItem(url: try scratch.makeFile(named: "old.txt"), origin: .userFile)
        let initial = try store.save(id: id, label: ShelfLabel(), items: [old], placement: nil, isOpen: true)
        try FileManager.default.removeItem(at: old.url)
        #expect(store.restore(initial.shelf).unavailableCount == 1)

        let pending = ShelfItem(url: old.url, origin: .userFile)
        let good = ShelfItem(url: try scratch.makeFile(named: "new.txt"), origin: .userFile)
        let label = ShelfLabel(name: "Invoices")
        let result = try store.save(
            id: id, label: label, items: [pending, good], placement: nil, isOpen: true,
            known: ArchivedShelf.Item.bookmarks(for: [good], policy: .plain), preparedOnly: true)

        #expect(result.unsaved == [pending])
        let saved = try #require(try reloaded().shelf(id: id))
        #expect(saved.label == label)
        #expect(saved.items.map(\.id) == [old.id, good.id])
    }

    @Test func pinningUsesBookmarksMadeAhead() throws {
        // A thousand items bookmarked as the shelf was pinned froze it for most of a second.
        let file = try scratch.makeFile(named: "report.pdf")
        let item = ShelfItem(url: file, origin: .userFile)
        let ahead = ArchivedShelf.Item.bookmarks(for: [item], policy: .plain)
        try FileManager.default.removeItem(at: file)

        let store = makeStore()
        let saved = try store.save(
            id: UUID(), label: ShelfLabel(), items: [item], placement: nil, isOpen: true, known: ahead)

        #expect(saved.unsaved.isEmpty)
        #expect(saved.shelf.items.map(\.bookmark) == [try #require(ahead[item.id]).saved.bookmark])
    }

    @Test func savingAgainTakesNamesFromBookmarksMadeAheadNotFromTheDisk() throws {
        // A thousand names read from the disk on every save paused a pinned shelf each time it was moved.
        let item = ShelfItem(url: try scratch.makeFile(named: "report.pdf"), origin: .userFile)
        let id = UUID()
        let store = makeStore()
        try store.save(id: id, label: ShelfLabel(), items: [item], placement: nil, isOpen: true)
        // A name the disk wouldn't give: seeing it saved shows where the name came from.
        let made = try #require(ArchivedShelf.Item.bookmarks(for: [item], policy: .plain)[item.id])
        let ahead = ItemBookmark(
            url: item.url,
            saved: ArchivedShelf.Item(
                bookmark: made.saved.bookmark, origin: .userFile, displayName: "Read Earlier", id: item.id))

        let again = try store.save(
            id: id, label: ShelfLabel(), items: [item], placement: nil, isOpen: true, known: [item.id: ahead])

        #expect(again.shelf.items.map(\.displayName) == ["Read Earlier"])
    }

    @Test func anItemRenamedSinceItsBookmarkWasMadeHasItsNameReadAgain() throws {
        let file = try scratch.makeFile(named: "draft.txt")
        let item = ShelfItem(url: file, origin: .materialized)
        let id = UUID()
        let store = makeStore()
        try store.save(id: id, label: ShelfLabel(), items: [item], placement: nil, isOpen: true)
        let ahead = ArchivedShelf.Item.bookmarks(for: [item], policy: .plain)
        let renamedFile = scratch.url.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: file, to: renamedFile)
        let renamed = ShelfItem(id: item.id, url: renamedFile, origin: .materialized)

        let again = try store.save(
            id: id, label: ShelfLabel(), items: [renamed], placement: nil, isOpen: true, known: ahead)

        #expect(again.shelf.items.map(\.displayName) == ["final.txt"])
    }

    @Test func aBookmarkThePinnedShelfSavedAlreadyWinsOverOneMadeAhead() throws {
        // The saved one may be the only way to the file (a shelf shown again from it).
        let file = try scratch.makeFile(named: "report.pdf")
        let item = ShelfItem(url: file, origin: .userFile)
        let id = UUID()
        let store = makeStore()
        let first = try store.save(id: id, label: ShelfLabel(), items: [item], placement: nil, isOpen: true)
        let other = ShelfItem(id: item.id, url: try scratch.makeFile(named: "elsewhere.txt"), origin: .userFile)
        let ahead = ArchivedShelf.Item.bookmarks(for: [other], policy: .plain)

        let again = try store.save(
            id: id, label: ShelfLabel(), items: [item], placement: nil, isOpen: true, known: ahead)

        #expect(again.shelf.items.map(\.bookmark) == first.shelf.items.map(\.bookmark))
    }
}

@Suite("ShelfLabel")
struct ShelfLabelTests {
    @Test func namesAreTidied() {
        #expect(ShelfLabel(name: "  Invoices \n").name == "Invoices")
        #expect(ShelfLabel(name: "Two\nLines").name == "Two Lines")
        #expect(ShelfLabel(name: "   ").name == nil)
        #expect(ShelfLabel(name: "").name == nil)
        #expect(ShelfLabel(name: nil).name == nil)
    }

    @Test func longNamesAreCut() {
        let long = String(repeating: "é", count: 100)
        #expect(ShelfLabel(name: long).name?.count == ShelfLabel.maximumNameLength)
    }

    @Test func anEmptyLabelIsEmpty() {
        #expect(ShelfLabel().isEmpty)
        #expect(!ShelfLabel(name: "A").isEmpty)
        #expect(!ShelfLabel(color: .blue).isEmpty)
    }

    @Test func aShelfIsTitledByItsNameOrWhatIsOnIt() {
        #expect(ShelfLabel(name: "Trip").title(forItemsNamed: ["a.jpg"]) == "Trip")
        #expect(ShelfLabel().title(forItemsNamed: []) == "Empty Shelf")
        #expect(ShelfLabel().title(forItemsNamed: ["Report.pdf"]) == "Report.pdf")
        #expect(ShelfLabel().title(forItemsNamed: ["Report.pdf", "b", "c"]) == "Report.pdf and 2 more")
    }

    @Test func aLabelSurvivesEncoding() throws {
        let label = ShelfLabel(name: "Photos", color: .purple)
        let decoded = try JSONDecoder().decode(ShelfLabel.self, from: JSONEncoder().encode(label))
        #expect(decoded == label)
    }
}

@Suite("Recent shelves with labels")
struct RecentShelfLabelTests {
    @Test func aClosedShelfKeepsItsLabel() throws {
        let scratch = try TemporaryDirectory()
        let file = try scratch.makeFile(named: "a.txt")
        let url = scratch.url.appendingPathComponent("RecentShelves.json")
        let archive = RecentShelfArchive(fileURL: url, policy: .plain)
        try archive.archive(
            items: [ShelfItem(url: file, origin: .userFile)], label: ShelfLabel(name: "Trip", color: .orange))

        let reloaded = RecentShelfArchive(fileURL: url, policy: .plain)
        try reloaded.load()
        #expect(reloaded.shelves.first?.label == ShelfLabel(name: "Trip", color: .orange))
    }
}

@Suite("Cleanup references")
struct CleanupReferencesTests {
    let open = [URL(fileURLWithPath: "/a")]
    let recent = [URL(fileURLWithPath: "/b")]
    let pinned = [URL(fileURLWithPath: "/c")]

    @Test func everyKindOfShelfCounts() {
        #expect(ItemStorage.cleanupReferences(open: open, saved: [recent, pinned]) == open + recent + pinned)
    }

    @Test func nothingIsCleanedUpWhileAListOfShelvesIsUnknown() {
        // A list that failed to load may hold anything.
        #expect(ItemStorage.cleanupReferences(open: open, saved: [recent, nil]) == nil)
        #expect(ItemStorage.cleanupReferences(open: open, saved: [nil, pinned]) == nil)
    }
}
