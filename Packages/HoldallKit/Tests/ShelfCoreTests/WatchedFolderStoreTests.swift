import Foundation
import Testing

@testable import ShelfCore

@Suite("WatchedFolderStore")
struct WatchedFolderStoreTests {
    let scratch: TemporaryDirectory
    let storeURL: URL

    init() throws {
        scratch = try TemporaryDirectory()
        storeURL = scratch.url.appendingPathComponent("WatchedFolders.json")
    }

    private func reloaded() throws -> WatchedFolderStore {
        let store = WatchedFolderStore(fileURL: storeURL)
        try store.load()
        return store
    }

    private func folder(_ name: String, rules: WatchRules = .everything) -> WatchedFolder {
        WatchedFolder(bookmark: Data(name.utf8), name: name, rules: rules)
    }

    @Test func aWatchedFolderSurvivesAReloadWithEverythingAboutIt() throws {
        let store = WatchedFolderStore(fileURL: storeURL)
        var downloads = folder("Downloads", rules: WatchRules(match: .any, criteria: [.kind(is: true, .pdf)]))
        try store.add(downloads)
        downloads.isPaused = true
        downloads.shelfID = UUID()
        try store.update(downloads)
        try store.add(folder("Screenshots", rules: .screenshots))
        let loaded = try reloaded()
        #expect(loaded.folders.map(\.name) == ["Downloads", "Screenshots"])
        #expect(loaded.folders.first == downloads)
    }

    @Test func removingForgetsIt() throws {
        let store = WatchedFolderStore(fileURL: storeURL)
        let a = folder("A")
        try store.add(a)
        try store.add(folder("B"))
        try store.remove(id: a.id)
        #expect(try reloaded().folders.map(\.name) == ["B"])
    }

    @Test func thereIsALimit() throws {
        let store = WatchedFolderStore(fileURL: storeURL)
        for number in 0..<WatchedFolderStore.limit {
            try store.add(folder("F\(number)"))
        }
        #expect(throws: WatchedFolderStore.TooMany.self) { try store.add(folder("one more")) }
        #expect(try reloaded().folders.count == WatchedFolderStore.limit)
    }

    @Test func aFailedWriteChangesNothing() throws {
        // Its folder can't be made: a file is in the way.
        let blocker = try scratch.makeFile(named: "blocker")
        let store = WatchedFolderStore(fileURL: blocker.appendingPathComponent("WatchedFolders.json"))
        #expect(throws: (any Error).self) { try store.add(folder("A")) }
        #expect(store.folders.isEmpty)
    }

    @Test func updatingAFolderThatIsGoneDoesNothing() throws {
        let store = WatchedFolderStore(fileURL: storeURL)
        try store.update(folder("never added"))
        #expect(store.folders.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))
    }
}
