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

    @Test func archivedShelvesSurviveAReload() throws {
        let file = try scratch.makeFile(named: "notes.txt")
        let archive = makeArchive()
        let saved = try #require(try archive.archive(items: [ShelfItem(url: file, origin: .userFile)]))

        let reloaded = makeArchive()
        try reloaded.load()
        #expect(reloaded.shelves == [saved])
        #expect(reloaded.shelves.first?.items.first?.displayName == "notes.txt")
    }

    @Test func theNextShelfToReopenPassesOverOthers() throws {
        let file = try scratch.makeFile(named: "a.txt")
        let archive = makeArchive()
        #expect(archive.newest(besides: []) == nil)
        let older = try #require(try archive.archive(items: [ShelfItem(url: file, origin: .userFile)]))
        let newer = try #require(try archive.archive(items: [ShelfItem(url: file, origin: .userFile)]))
        #expect(archive.newest(besides: []) == newer)
        #expect(archive.newest(besides: [newer.id]) == older)
        #expect(archive.newest(besides: [newer.id, older.id]) == nil)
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

    /// Nothing says for sure whether a file is deleted or only away, so whatever doesn't open stays.
    @Test(arguments: [false, true])
    func whatDoesNotOpenStaysInRecent(besideOthers: Bool) throws {
        let drive = try DiskImage(in: scratch.url)
        defer { drive.detach() }
        let onDrive = drive.volume.appendingPathComponent("away.txt")
        try Data("away".utf8).write(to: onDrive)
        let deleted = try scratch.makeFile(named: "deleted.txt")
        let files = (besideOthers ? [try scratch.makeFile(named: "kept.txt")] : []) + [deleted, onDrive]
        let archive = makeArchive()
        let shelf = try #require(
            try archive.archive(items: files.map { ShelfItem(url: $0, origin: .userFile) }))
        #expect(archive.mountsDrives(for: shelf))
        try FileManager.default.removeItem(at: deleted)
        drive.detach()

        let restored = RecentShelfArchive.resolve(shelf, policy: .plain, mounts: false)
        #expect(restored.items.map(\.url.lastPathComponent) == (besideOthers ? ["kept.txt"] : []))
        #expect(restored.isOutOfReach == !besideOthers)
        try archive.didRestore(shelf, restored)
        let waiting = try #require(archive.shelves.first)
        #expect(waiting.items.map(\.displayName) == ["deleted.txt", "away.txt"])
        // Closing the part that opened mustn't overwrite the part that waits.
        #expect((waiting.id == shelf.id) == !besideOthers)
        #expect(!archive.mountsDrives(for: waiting))

        try drive.attach()
        var back = RecentShelfArchive.resolve(waiting, policy: .plain, mounts: false)
        // For some milliseconds after a drive mounts, macOS may not find a file that is already there.
        let deadline = Date().addingTimeInterval(5)
        while back.items.isEmpty, Date() < deadline {
            usleep(5000)
            back = RecentShelfArchive.resolve(waiting, policy: .plain, mounts: false)
        }
        #expect(back.items.map(\.url.lastPathComponent) == ["away.txt"])
        try archive.didRestore(waiting, back)
        #expect(archive.shelves.map { $0.items.map(\.displayName) } == [["deleted.txt"]])
    }

    /// A server that is off is waited for once, not at every ⌃⌥⌘R. A shelf that opened and closed since starts again.
    @Test func aDriveThatDidNotAnswerIsNotMountedAgain() throws {
        let archive = makeArchive()
        let items = [ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)]
        let shelf = try #require(try archive.archive(items: items))
        archive.didNotAnswer(shelf)
        #expect(!archive.mountsDrives(for: shelf))
        try archive.didRestore(shelf, RecentShelfArchive.resolve(shelf, policy: .plain, mounts: false))
        let again = try #require(try archive.archive(id: shelf.id, items: items))
        #expect(archive.mountsDrives(for: again))
    }

    /// The file that couldn't be read is kept, and Recent works again.
    @Test func startingOverSetsTheUnreadableFileAside() throws {
        let archive = makeArchive()
        for unreadable in ["{", #"{"version": 9}"#] {
            try Data(unreadable.utf8).write(to: archiveURL)
            #expect(throws: (any Error).self) { try archive.load() }
            try archive.startOver()
            #expect(archive.shelves.isEmpty)
            try archive.archive(items: [ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)])
            try archive.load()
            #expect(archive.shelves.count == 1)
        }
        let folder = archiveURL.deletingLastPathComponent()
        let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("unreadable") }
        #expect(Set(try kept.map { try String(contentsOf: $0, encoding: .utf8) }) == ["{", #"{"version": 9}"#])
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

    // MARK: Items arriving late

    @Test func lateItemsJoinTheirShelfWhereItIs() throws {
        // A link preview or a file promise lands after its shelf closed: it joins the shelf in Recent, in place.
        let archive = makeArchive()
        let older = try #require(
            try archive.archive(items: [ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)]))
        let newer = try #require(
            try archive.archive(items: [ShelfItem(url: try scratch.makeFile(named: "b.txt"), origin: .userFile)]))

        let late = ShelfItem(url: try scratch.makeFile(named: "late.txt"), origin: .materialized)
        let unsaved = try archive.add([late], toShelf: older.id)
        #expect(unsaved.isEmpty)
        #expect(archive.shelves.map(\.id) == [newer.id, older.id])
        let updated = try #require(archive.shelves.last)
        #expect(updated.items.map(\.displayName) == ["a.txt", "late.txt"])
        #expect(updated.closedAt == older.closedAt)
        #expect(updated.items.last?.id == late.id)

        let reloaded = makeArchive()
        try reloaded.load()
        #expect(reloaded.shelves == archive.shelves)
    }

    @Test func lateItemsArchiveAShelfThatClosedEmpty() throws {
        // Dropped a link and closed the shelf at once: it closed empty, so it wasn't kept. Its late item keeps it.
        let archive = makeArchive()
        let existing = try #require(
            try archive.archive(items: [ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)]))
        let id = UUID()
        let late = ShelfItem(url: try scratch.makeFile(named: "late.txt"), origin: .materialized)
        let label = ShelfLabel(name: "Reading", color: .blue)

        #expect(try archive.add([late], toShelf: id, label: label).isEmpty)
        #expect(archive.shelves.map(\.id) == [id, existing.id])
        #expect(archive.shelves.first?.label == label)
        #expect(archive.shelves.first?.items.map(\.displayName) == ["late.txt"])
    }

    @Test func lateItemsUseOnlyTheBookmarksPreparedWhileTheyWereReachable() throws {
        let archive = makeArchive()
        let id = UUID()
        let first = ShelfItem(url: try scratch.makeFile(named: "first.txt"), origin: .userFile)
        let late = ShelfItem(url: try scratch.makeFile(named: "late.txt"), origin: .userFile)
        let skipped = ShelfItem(url: try scratch.makeFile(named: "skipped.txt"), origin: .userFile)
        let made = ArchivedShelf.Item.bookmarks(for: [first, late], policy: .plain)
        try FileManager.default.removeItem(at: first.url)
        try FileManager.default.removeItem(at: late.url)
        #expect(try archive.add([first], toShelf: id, prepared: made).isEmpty)
        #expect(try archive.add([late, skipped], toShelf: id, prepared: made) == [skipped])
        #expect(archive.shelves.first?.items.map(\.id) == [first.id, late.id])
    }

    @Test func lateItemsAlreadyKeptAreNotAddedTwice() throws {
        let archive = makeArchive()
        let item = ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)
        let shelf = try #require(try archive.archive(items: [item]))
        #expect(try archive.add([item], toShelf: shelf.id).isEmpty)
        #expect(archive.shelves.first?.items.count == 1)
    }

    @Test func lateItemsThatCantBeSavedComeBack() throws {
        let archive = makeArchive()
        let shelf = try #require(
            try archive.archive(items: [ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)]))
        let gone = ShelfItem(url: scratch.url.appendingPathComponent("gone.txt"), origin: .materialized)
        let before = archive.shelves

        #expect(try archive.add([gone], toShelf: shelf.id) == [gone])
        #expect(try archive.add([gone], toShelf: UUID()) == [gone])
        #expect(archive.shelves == before)
    }

    // MARK: Failed saves

    /// An archive in a folder that can be made read-only, so its next save fails.
    private func makeArchiveInFolder(capacity: Int = 20) throws -> (RecentShelfArchive, folder: URL) {
        let folder = scratch.url.appendingPathComponent("Metadata", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let archive = RecentShelfArchive(
            fileURL: folder.appendingPathComponent("RecentShelves.json"), capacity: capacity, policy: .plain)
        return (archive, folder)
    }

    /// Runs `body` while `folder` can't be written to.
    private func whileReadOnly(_ folder: URL, _ body: () throws -> Void) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        try body()
    }

    /// What the archive in `folder` holds on disk, read afresh.
    private func onDisk(_ folder: URL) throws -> [ArchivedShelf] {
        let reloaded = RecentShelfArchive(fileURL: folder.appendingPathComponent("RecentShelves.json"), policy: .plain)
        try reloaded.load()
        return reloaded.shelves
    }

    @Test func aFailedSaveChangesNothingInMemory() throws {
        // Memory and disk must agree: cleanup trusts memory, and a shelf still on disk must keep its files.
        let (archive, folder) = try makeArchiveInFolder()
        let first = try #require(
            try archive.archive(items: [ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)]))
        let second = try #require(
            try archive.archive(items: [ShelfItem(url: try scratch.makeFile(named: "b.txt"), origin: .userFile)]))
        let before = archive.shelves
        #expect(try onDisk(folder) == before)

        let new = ShelfItem(url: try scratch.makeFile(named: "c.txt"), origin: .userFile)
        try whileReadOnly(folder) {
            #expect(throws: (any Error).self) { try archive.archive(items: [new]) }
            #expect(archive.shelves == before)
            #expect(throws: (any Error).self) { try archive.remove(id: first.id) }
            #expect(archive.shelves == before)
            #expect(throws: (any Error).self) { try archive.removeAll() }
            #expect(archive.shelves == before)
            // Late items, to a kept shelf or a new one: refused alike.
            #expect(throws: (any Error).self) { try archive.add([new], toShelf: first.id) }
            #expect(archive.shelves == before)
            #expect(throws: (any Error).self) { try archive.add([new], toShelf: UUID()) }
            #expect(archive.shelves == before)
            // Archiving a shelf again (it closed again) replaces it in place: refused alike.
            #expect(throws: (any Error).self) { try archive.archive(id: second.id, items: [new]) }
            #expect(archive.shelves == before)
        }
        #expect(try onDisk(folder) == before)
    }

    @Test func aFailedSaveDoesNotEvictAShelfStillOnDisk() throws {
        // The failure a review reproduced: a full archive evicts its oldest shelf in memory, the save fails, and
        // cleanup then deletes the files of a shelf still saved on disk.
        let storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
        let (archive, folder) = try makeArchiveInFolder(capacity: 1)
        let oldFile = try storage.writeText("Previously saved")
        let old = try #require(try archive.archive(items: [ShelfItem(url: oldFile, origin: .materialized)]))
        let newFile = try storage.writeText("New shelf")

        try whileReadOnly(folder) {
            #expect(throws: (any Error).self) {
                try archive.archive(items: [ShelfItem(url: newFile, origin: .materialized)])
            }
        }
        #expect(archive.shelves.map(\.id) == [old.id])
        #expect(try onDisk(folder).map(\.id) == [old.id])

        // Past the grace period, cleanup keeps what the saved shelf refers to.
        try storage.removeUnreferencedItems(
            keeping: archive.referencedFiles, unchangedFor: 600, now: Date().addingTimeInterval(1200))
        #expect(FileManager.default.fileExists(atPath: oldFile.path))
    }

    @Test func removeDeletesOnlyTheGivenShelf() throws {
        let file = try scratch.makeFile(named: "a.txt")
        let archive = makeArchive()
        let first = try #require(try archive.archive(items: [ShelfItem(url: file, origin: .userFile)]))
        let second = try #require(try archive.archive(items: [ShelfItem(url: file, origin: .userFile)]))
        try archive.remove(id: first.id)
        #expect(archive.shelves.map(\.id) == [second.id])
    }

    // MARK: Bookmarks made ahead

    @Test func bookmarksMadeAheadAreKeyedByItem() throws {
        let first = ShelfItem(url: try scratch.makeFile(named: "one.txt"), origin: .userFile)
        let second = ShelfItem(url: try scratch.makeFile(named: "two.txt"), origin: .materialized)
        let gone = ShelfItem(url: scratch.url.appendingPathComponent("never there.txt"), origin: .userFile)

        let made = ArchivedShelf.Item.bookmarks(for: [first, second, gone], policy: .plain)

        #expect(Set(made.keys) == [first.id, second.id])
        #expect(made[first.id]?.saved.displayName == "one.txt")
        #expect(made[first.id]?.url == first.url)
        #expect(made[second.id]?.saved.origin == .materialized)
    }

    @Test func aBookmarkMadeAheadIsKeptOnlyForAnItemStillWhereItWasMade() throws {
        // What upholds "a bookmark is never used for another file than its item's": results arrive later, and the
        // item may have been removed or renamed meanwhile.
        let kept = ShelfItem(url: try scratch.makeFile(named: "kept.txt"), origin: .userFile)
        let removed = ShelfItem(url: try scratch.makeFile(named: "removed.txt"), origin: .userFile)
        let renamed = ShelfItem(url: try scratch.makeFile(named: "old name.txt"), origin: .materialized)
        let made = ArchivedShelf.Item.bookmarks(for: [kept, removed, renamed], policy: .plain)
        let renamedNow = ShelfItem(
            id: renamed.id, url: scratch.url.appendingPathComponent("new name.txt"), origin: .materialized)

        let current = ItemBookmark.current(made, for: [kept, renamedNow])

        #expect(Set(current.keys) == [kept.id])
    }

    @Test func closingUsesBookmarksMadeAheadInsteadOfMakingThemAgain() throws {
        // A thousand items bookmarked as the shelf closed froze it for most of a second.
        let file = try scratch.makeFile(named: "report.pdf")
        let item = ShelfItem(url: file, origin: .userFile)
        let ahead = ArchivedShelf.Item.bookmarks(for: [item], policy: .plain)
        // Out of reach by the time the shelf closes: only the bookmark made ahead can save it.
        try FileManager.default.removeItem(at: file)

        let archive = makeArchive()
        let saved = try #require(try archive.archive(items: [item], known: ahead))

        #expect(saved.items.map(\.bookmark) == [try #require(ahead[item.id]).saved.bookmark])
        #expect(saved.items.map(\.id) == [item.id])
    }

    @Test func anItemWithNoBookmarkMadeAheadIsBookmarkedAsItCloses() throws {
        let early = ShelfItem(url: try scratch.makeFile(named: "early.txt"), origin: .userFile)
        let late = ShelfItem(url: try scratch.makeFile(named: "late.txt"), origin: .userFile)
        let ahead = ArchivedShelf.Item.bookmarks(for: [early], policy: .plain)

        let archive = makeArchive()
        let saved = try #require(try archive.archive(items: [early, late], known: ahead))

        #expect(saved.items.map(\.id) == [early.id, late.id])
    }

    @Test func quittingWithAnUnpreparedItemDoesNotConsumeOtherShelvesBeforeConfirmation() throws {
        let archive = makeArchive()
        let first = ShelfItem(url: try scratch.makeFile(named: "first.txt"), origin: .userFile)
        let other = ShelfItem(url: try scratch.makeFile(named: "other.txt"), origin: .userFile)
        let missing = ShelfItem(url: scratch.url.appendingPathComponent("gone.txt"), origin: .userFile)
        let known = ArchivedShelf.Item.bookmarks(for: [first, other], policy: .plain)
        let earlier = try #require(try archive.archive(items: [first]))
        let closing = [
            (id: UUID(), label: ShelfLabel(), items: [first], known: known),
            (id: UUID(), label: ShelfLabel(name: "Keep"), items: [other, missing], known: known),
        ]
        let refusal = #expect(throws: ItemBookmark.NotPrepared.self) { try archive.archiveOnQuit(closing) }
        #expect(refusal?.items == [missing.id])
        try archive.load()
        #expect(archive.shelves == [earlier])

        try archive.archiveOnQuit(closing, skippingUnprepared: true)
        try archive.load()
        #expect(archive.shelves.map(\.id) == [closing[1].id, closing[0].id, earlier.id])
        #expect(archive.shelves.first?.items.map(\.id) == [other.id])
        #expect(archive.shelves.first?.label?.name == "Keep")
    }

    /// Recent has room for `capacity`: the open shelves opened first would be lost, and nothing is written until the
    /// user agrees to losing that many.
    @Test func quittingWithMoreShelvesThanRecentKeepsNeedsConsent() throws {
        let archive = makeArchive(capacity: 2)
        let item = ShelfItem(url: try scratch.makeFile(named: "a.txt"), origin: .userFile)
        let known = ArchivedShelf.Item.bookmarks(for: [item], policy: .plain)
        let closing = (0..<4).map { _ in (id: UUID(), label: ShelfLabel(), items: [item], known: known) }
        let earlier = try #require(try archive.archive(items: [item]))
        for consent in [0, 1] {
            let refusal = #expect(throws: RecentShelfArchive.TooManyShelves.self) {
                try archive.archiveOnQuit(closing, losing: consent)
            }
            #expect(refusal?.excess == 2)
        }
        try archive.load()
        #expect(archive.shelves == [earlier])
        try archive.archiveOnQuit(closing, losing: 2)
        #expect(archive.shelves.map(\.id) == [closing[3].id, closing[2].id])
        // Exactly full is fine: only shelves closed before make way.
        try archive.archiveOnQuit(Array(closing.prefix(2)))
        #expect(archive.shelves.map(\.id) == [closing[1].id, closing[0].id])
    }

    @Test func aPreparedSaveCannotFallBackToOpeningFilesOrPartiallyReplaceRecent() throws {
        let archive = makeArchive()
        let first = ShelfItem(url: try scratch.makeFile(named: "first.txt"), origin: .userFile)
        let second = ShelfItem(url: try scratch.makeFile(named: "second.txt"), origin: .userFile)
        let saved = try #require(try archive.archive(items: [first]))
        let known = ArchivedShelf.Item.bookmarks(for: [first], policy: .plain)
        // The second file is readable but has no bookmark yet. A UI save must wait, never make one here.
        let refusal = #expect(throws: ItemBookmark.NotPrepared.self) {
            try archive.archive(id: saved.id, items: [first, second], known: known, preparedOnly: true)
        }
        #expect(refusal?.items == [second.id])
        #expect(archive.shelves == [saved])
    }

    @Test func aBookmarkMadeAheadTakesTheNameItsItemHasNow() throws {
        let file = try scratch.makeFile(named: "draft.txt")
        let item = ShelfItem(url: file, origin: .materialized)
        let ahead = ArchivedShelf.Item.bookmarks(for: [item], policy: .plain)
        let renamedFile = scratch.url.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: file, to: renamedFile)
        let renamed = ShelfItem(id: item.id, url: renamedFile, origin: .materialized)

        let archive = makeArchive()
        let saved = try #require(try archive.archive(items: [renamed], known: ahead))

        #expect(saved.items.first?.displayName == "final.txt")
        let restored = RecentShelfArchive.resolve(saved, policy: .plain, mounts: false)
        #expect(restored.items.map(\.url.lastPathComponent) == ["final.txt"])
    }

    @Test func closingImmediatelyAfterAMoveUsesTheNewLocation() throws {
        let source = ShelfItem(url: try scratch.makeFile(named: "old.txt"), origin: .userFile)
        let known = ArchivedShelf.Item.bookmarks(for: [source], policy: .plain)
        let folder = try TemporaryDirectory()
        let moved = ShelfItem(id: source.id, url: try folder.makeFile(named: "old.txt"), origin: .userFile)
        try FileManager.default.removeItem(at: source.url)

        let saved = try #require(try makeArchive().archive(items: [moved], known: known))
        let restored = RecentShelfArchive.resolve(saved, policy: .plain, mounts: false)
        #expect(restored.items.first?.url.standardizedFileURL == moved.url.standardizedFileURL)
    }

    @Test func aBookmarkMadeForAnotherItemIsNotUsed() throws {
        let item = ShelfItem(url: try scratch.makeFile(named: "mine.txt"), origin: .userFile)
        let other = ShelfItem(url: try scratch.makeFile(named: "other.txt"), origin: .userFile)
        let ahead = ArchivedShelf.Item.bookmarks(for: [other], policy: .plain)

        let archive = makeArchive()
        let saved = try #require(try archive.archive(items: [item], known: ahead))

        #expect(saved.items.first?.displayName == "mine.txt")
        #expect(saved.items.first?.bookmark != ahead[other.id]?.saved.bookmark)
    }

    @Test func restoringProvidesWarmBookmarksReadyForResaving() throws {
        let file = try scratch.makeFile(named: "notes.txt")
        let item = ShelfItem(url: file, origin: .userFile)
        let archive = makeArchive()
        let saved = try #require(try archive.archive(items: [item]))

        let restored = RecentShelfArchive.resolve(saved, policy: .plain, mounts: false)
        let restoredItem = try #require(restored.items.first)
        let warm = try #require(restored.bookmarks[restoredItem.id])
        #expect(warm.url == restoredItem.url)
        #expect(warm.saved.displayName == "notes.txt")
        #expect(warm.saved.id == restoredItem.id)

        // Removing the file proves re-archiving reuses the warm bookmark without hitting disk.
        try FileManager.default.removeItem(at: file)
        let resaved = try #require(try archive.archive(items: restored.items, known: restored.bookmarks))
        #expect(resaved.items.map(\.id) == [restoredItem.id])
        #expect(resaved.items.map(\.displayName) == ["notes.txt"])
    }
}
