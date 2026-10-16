import Foundation
import Testing

@testable import ShelfCore

@Suite("ItemStorage cleanup")
struct StorageCleanupTests {
    let scratch: TemporaryDirectory
    let storage: ItemStorage
    let now = Date()
    let hour: TimeInterval = 3600

    init() throws {
        scratch = try TemporaryDirectory()
        storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items", isDirectory: true))
    }

    /// Makes an item directory look untouched for `seconds`.
    private func age(_ file: URL, by seconds: TimeInterval) throws {
        let directory = file.deletingLastPathComponent()
        let past = now.addingTimeInterval(-seconds)
        for url in [file, directory] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.setAttributes(
                [.creationDate: past, .modificationDate: past], ofItemAtPath: url.path)
        }
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func unreferencedItemsAreDeletedAndReferencedOnesKept() throws {
        let kept = try storage.writeText("still on a shelf")
        let dropped = try storage.writeText("removed from its shelf")
        try age(kept, by: 2 * hour)
        try age(dropped, by: 2 * hour)

        let removed = try storage.removeUnreferencedItems(keeping: [kept], unchangedFor: hour, now: now)

        #expect(removed == [dropped.deletingLastPathComponent().standardizedFileURL])
        #expect(exists(kept))
        #expect(!exists(dropped.deletingLastPathComponent()))
    }

    @Test func recentlyChangedItemsAreKept() throws {
        // A drop still arriving (a promise being written) isn't on any shelf yet.
        let arriving = try storage.writeText("being written")
        try age(arriving, by: 5 * 60)
        #expect(try storage.removeUnreferencedItems(keeping: [], unchangedFor: hour, now: now).isEmpty)
        #expect(exists(arriving))
    }

    @Test func emptiedItemsAreDeleted() throws {
        // Dragged out with a move: the file is gone, its directory is left behind.
        let moved = try storage.writeText("moved away")
        try FileManager.default.removeItem(at: moved)
        try age(moved, by: 2 * hour)
        #expect(try storage.removeUnreferencedItems(keeping: [], unchangedFor: hour, now: now).count == 1)
        #expect(!exists(moved.deletingLastPathComponent()))
    }

    @Test func onlyItemDirectoriesAreEverTouched() throws {
        let root = storage.rootDirectory
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stray = root.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        let looseFile = root.appendingPathComponent("readme.txt")
        try Data("x".utf8).write(to: looseFile)
        // A link to a folder elsewhere, named like an item: neither deleted nor followed.
        let outside = scratch.url.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let precious = outside.appendingPathComponent("precious.txt")
        try Data("keep".utf8).write(to: precious)
        let link = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        for url in [stray, looseFile, link, precious] {
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-9 * hour)], ofItemAtPath: url.path)
        }

        #expect(try storage.removeUnreferencedItems(keeping: [], unchangedFor: hour, now: now).isEmpty)
        #expect(exists(stray) && exists(looseFile) && exists(precious))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }

    @Test func referencesMatchThroughLinkedPaths() throws {
        // /var is a link to /private/var: a reference spelled either way protects the item.
        let item = try storage.writeText("spelled differently")
        try age(item, by: 2 * hour)
        let otherSpelling = URL(fileURLWithPath: item.resolvingSymlinksInPath().path)
        #expect(try storage.removeUnreferencedItems(keeping: [otherSpelling], unchangedFor: hour, now: now).isEmpty)
        #expect(exists(item))
    }

    @Test func missingStorageIsNothingToClean() throws {
        #expect(try storage.removeUnreferencedItems(keeping: [], unchangedFor: hour, now: now).isEmpty)
    }
}
