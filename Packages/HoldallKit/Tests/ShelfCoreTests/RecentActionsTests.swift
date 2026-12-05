import Foundation
import Testing

@testable import ShelfCore

@Suite("RecentActions")
struct RecentActionsTests {
    @Test func recordsMostRecentFirstAndDeduplicates() {
        var recent = RecentActions()
        recent.record(.copyPath)
        recent.record(.compress)
        recent.record(.copyPath)
        #expect(recent.actions == [.copyPath, .compress])
    }

    @Test func roundTripsIncludingSavedFoldersAndPreservesUnknownFutureTokens() throws {
        let folderID = UUID()
        let recent = RecentActions(actions: [.copy(to: .saved(folderID)), .compress])
        let data = try recent.encoded()
        let decoded = try RecentActions(data: data)
        #expect(decoded.actions == [.copy(to: .saved(folderID)), .compress])

        // Simulate a newer app version writing an unknown action token alongside a known one.
        let futureJSON = Data(#"{"version":1,"actions":["futureAction","compress"]}"#.utf8)
        var loaded = try RecentActions(data: futureJSON)
        #expect(loaded.actions == [.compress])
        loaded.record(.copyPath)
        let saved = String(decoding: try loaded.encoded(), as: UTF8.self)
        #expect(saved.contains("futureAction"))
        #expect(saved.contains("copyPath"))
        #expect(saved.contains("compress"))
    }

    @Test func refusesLaterFormatVersions() {
        let futureVersion = Data(#"{"version":2,"actions":["compress"]}"#.utf8)
        #expect(throws: RecentActions.LoadError.unsupportedVersion(2)) {
            _ = try RecentActions(data: futureVersion)
        }
    }

    @Test func everyCatalogActionHasSymbolAndRoundTripsStorageKey() {
        let id = UUID()
        for action in ShelfAction.catalog(savedFolders: [id]) {
            #expect(!action.symbolName.isEmpty)
            #expect(ShelfAction(storageKey: action.storageKey) == action)
        }
    }
}
