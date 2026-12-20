import Foundation
import Testing

@testable import ShelfCore

@Suite("VersionedFile")
struct VersionedFileTests {
    let scratch: TemporaryDirectory

    init() throws {
        scratch = try TemporaryDirectory()
    }

    private func file(holding json: String) throws -> URL {
        let url = scratch.url.appendingPathComponent("\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        return url
    }

    private struct Contents: Codable, Equatable {
        var version = 1
        var names: [String]
    }

    @Test func whatIsSavedComesBackAndNothingSavedIsNothing() throws {
        let file = VersionedFile<Contents>(url: scratch.url.appendingPathComponent("new folder/names.json"))
        #expect(try file.load() == nil)
        try file.save(Contents(names: ["a", "b"]))
        #expect(try file.load() == Contents(names: ["a", "b"]))
    }

    /// Whatever the later version did with the rest of the format.
    @Test func aFileFromALaterVersionIsRefused() throws {
        let url = try file(holding: #"{"version": 2, "people": {}}"#)
        #expect(throws: UnsupportedVersion(version: 2)) { try VersionedFile<Contents>(url: url).load() }
    }

    /// As the stores have written them since 0.4. Recent shelves alone keep their dates as text.
    @Test func filesUsersAlreadyHaveStillLoad() throws {
        let id = "5F0E3B1C-8C0B-4B0C-9E57-3A1D0C6B2F11"
        let item = #"{"bookmark": "YQ==", "origin": "userFile", "displayName": "a.txt"}"#

        let recent = RecentShelfArchive(
            fileURL: try file(
                holding:
                    #"{"version": 1, "shelves": [{"id": "\#(id)", "closedAt": "2026-12-01T10:00:00Z", "items": [\#(item)]}]}"#
            ), policy: .plain)
        try recent.load()
        #expect(recent.shelves.first?.closedAt == Date(timeIntervalSince1970: 1_796_119_200))
        #expect(recent.shelves.first?.items.first?.displayName == "a.txt")

        let pinned = PinnedShelfStore(
            fileURL: try file(
                holding:
                    #"{"version": 1, "shelves": [{"id": "\#(id)", "isOpen": true, "label": {}, "items": [\#(item)]}]}"#),
            policy: .plain)
        try pinned.load()
        #expect(pinned.shelves.first?.items.first?.bookmark == Data("a".utf8))

        let saved = SavedFolderStore(
            fileURL: try file(
                holding:
                    #"{"version": 1, "folders": [{"id": "\#(id)", "bookmark": "YQ==", "name": "Work", "path": "/w", "lastUsed": 5}]}"#
            ))
        try saved.load()
        #expect(saved.folders.first?.lastUsed == Date(timeIntervalSinceReferenceDate: 5))

        let watched = WatchedFolderStore(
            fileURL: try file(
                holding:
                    #"{"version": 1, "folders": [{"id": "\#(id)", "bookmark": "YQ==", "name": "In", "isPaused": true, "rules": {"match": "all", "criteria": []}}]}"#
            ))
        try watched.load()
        #expect(watched.folders.first?.isPaused == true)
    }
}
