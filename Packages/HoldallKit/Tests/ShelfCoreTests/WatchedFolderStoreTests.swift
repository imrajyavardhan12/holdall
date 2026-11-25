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

    @Test func missingFileLoadsAsEmpty() throws {
        #expect(try reloaded().folders.isEmpty)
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
        #expect(throws: WatchedFolderStore.StoreError.tooMany) { try store.add(folder("one more")) }
        #expect(try reloaded().folders.count == WatchedFolderStore.limit)
    }

    @Test func aLaterVersionIsRefusedAndLeftAsItWas() throws {
        let later = Data(#"{"version": 2, "folders": []}"#.utf8)
        try later.write(to: storeURL)
        let store = WatchedFolderStore(fileURL: storeURL)
        #expect(throws: WatchedFolderStore.StoreError.unsupportedVersion(2)) { try store.load() }
        #expect(try Data(contentsOf: storeURL) == later)
    }

    @Test func aFailedWriteChangesNothing() throws {
        let store = WatchedFolderStore(fileURL: scratch.url.appendingPathComponent("missing/WatchedFolders.json"))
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
