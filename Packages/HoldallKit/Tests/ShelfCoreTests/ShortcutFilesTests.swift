import Foundation
import Testing

@testable import ShelfCore

@Suite("ShortcutFiles")
struct ShortcutFilesTests {
    let scratch: TemporaryDirectory
    let storage: ItemStorage

    init() throws {
        scratch = try TemporaryDirectory()
        storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
    }

    /// As from the user's own folders: tests' files are in a temporary folder, which would make them copies.
    private func receive(_ files: [ShortcutFile], temporary: Bool = false) -> ShortcutFiles.Delivery {
        ShortcutFiles.receive(files, storage: storage, isTemporary: { _ in temporary })
    }

    private func file(url: URL?, name: String, data: Data = Data()) -> ShortcutFile {
        ShortcutFile(fileURL: url, name: name, data: { data })
    }

    @Test func onlyWebLinksAreKept() throws {
        let urls = try ["https://example.com", "HTTP://example.org", "file:///etc/hosts", "mailto:a@example.com"]
            .map { try #require(URL(string: $0)) }
        #expect(
            ShortcutFiles.webLinks(in: urls).map(\.absoluteString) == ["https://example.com", "HTTP://example.org"])
    }

    @Test func aPathLosesItsNoFollowPrefix() {
        let sent = URL(fileURLWithPath: "/.nofollow/Users/someone/Report.pdf")
        #expect(ShortcutFiles.location(of: sent).path == "/Users/someone/Report.pdf")
        let plain = URL(fileURLWithPath: "/Users/someone/Report.pdf")
        #expect(ShortcutFiles.location(of: plain) == plain)
        // Only as the whole first component.
        let lookalike = URL(fileURLWithPath: "/.nofollowed/Report.pdf")
        #expect(ShortcutFiles.location(of: lookalike) == lookalike)
    }

    @Test(arguments: [
        "/Users/someone/Library/Group Containers/group.com.apple.shortcuts.storage.ShortcutsCommandLine/Temporary/text.txt",
        "/Users/someone/Library/Containers/com.apple.shortcuts/Data/tmp/Made.pdf",
        "/private/var/folders/ab/cd/T/Made.pdf",
        "/var/folders/ab/cd/T/Made.pdf",
        "/tmp/Made.pdf",
        "/private/tmp/Made.pdf",
        "/private/var/tmp/Made.pdf",
        "/Users/someone/Library/Containers/com.apple.WorkflowKit.ShortcutsViewService/Data/tmp/Made.pdf",
        "/Users/someone/Library/Group Containers/group.is.workflow.shortcuts/Temporary/Made.pdf",
    ])
    func filesThatWontLastAreTemporary(path: String) {
        #expect(ShortcutFiles.isTemporary(path: path))
    }

    @Test(arguments: [
        "/Users/someone/Documents/Report.pdf",
        "/Users/someone/Library/Containers/com.example.app/Data/Report.pdf",
        "/Volumes/Backup/tmp/Report.pdf",
    ])
    func filesInPlaceAreNotTemporary(path: String) {
        #expect(!ShortcutFiles.isTemporary(path: path))
    }

    @Test func aFileInPlaceGoesOnTheShelfAsItself() throws {
        let original = try scratch.makeFile(named: "Report.pdf")
        let delivery = receive([file(url: original, name: "Report.pdf")])
        #expect(delivery.items.map(\.url.path) == [original.path])
        #expect(delivery.items.map(\.origin) == [.userFile])
        // The shelf holds on to its access.
        #expect(delivery.accessTokens.count == 1)
        #expect(delivery.failed == 0)
    }

    @Test func aFolderInPlaceGoesOnTheShelfAsItself() throws {
        let folder = scratch.url.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let delivery = receive([file(url: folder, name: "Project")])
        #expect(delivery.items.first?.origin == .userFile)
        #expect(delivery.items.first?.url.path == folder.path)
    }

    @Test func aTemporaryFileIsCopiedIn() throws {
        let made = try scratch.makeFile(named: "Made.pdf", contents: "made by a shortcut")
        let delivery = receive([file(url: made, name: "Made.pdf")], temporary: true)
        let item = try #require(delivery.items.first)
        #expect(item.origin == .materialized)
        #expect(item.url.lastPathComponent == "Made.pdf")
        #expect(storage.owns(item.url))
        #expect(try String(contentsOf: item.url, encoding: .utf8) == "made by a shortcut")
        // Nothing to hold on to: Holdall has its own copy.
        #expect(delivery.accessTokens.isEmpty)
        // The original is left for Shortcuts to clean up.
        #expect(FileManager.default.fileExists(atPath: made.path))
    }

    @Test func aTemporaryFolderIsCopiedIn() throws {
        let folder = scratch.url.appendingPathComponent("Made", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: folder.appendingPathComponent("Inside.txt"))
        let delivery = receive([file(url: folder, name: "Made")], temporary: true)
        let item = try #require(delivery.items.first)
        #expect(item.origin == .materialized)
        #expect(FileManager.default.fileExists(atPath: item.url.appendingPathComponent("Inside.txt").path))
    }

    @Test func aFileWithNoPathIsWrittenFromItsData() throws {
        let delivery = receive([file(url: nil, name: "Photo.png", data: Data([1, 2, 3]))])
        let item = try #require(delivery.items.first)
        #expect(item.origin == .materialized)
        #expect(item.url.lastPathComponent == "Photo.png")
        #expect(try Data(contentsOf: item.url) == Data([1, 2, 3]))
    }

    @Test func aPathThatCantBeReadFallsBackToItsData() throws {
        let gone = scratch.url.appendingPathComponent("Gone.txt")
        let delivery = receive([file(url: gone, name: "Gone.txt", data: Data("still here".utf8))])
        let item = try #require(delivery.items.first)
        #expect(item.origin == .materialized)
        #expect(try String(contentsOf: item.url, encoding: .utf8) == "still here")
        #expect(delivery.accessTokens.isEmpty)
    }

    @Test func untitledTextIsNamedAfterItsFirstLineAsDroppedTextIs() throws {
        let made = try scratch.makeFile(named: "text.txt", contents: "Shopping list\nmilk")
        let delivery = receive([file(url: made, name: "text.txt")], temporary: true)
        #expect(delivery.items.first?.url.lastPathComponent == "Shopping list.txt")
        // With a name of its own, it keeps it.
        let named = try scratch.makeFile(named: "Notes.txt", contents: "Shopping list")
        let kept = receive([file(url: named, name: "Notes.txt")], temporary: true)
        #expect(kept.items.first?.url.lastPathComponent == "Notes.txt")
    }

    @Test func untitledTextThatIsntValidTextIsStillKept() throws {
        let made = scratch.url.appendingPathComponent("text.txt")
        try Data([0xFF, 0xFE, 0x00, 0xC3]).write(to: made)
        let delivery = receive([file(url: made, name: "text.txt")], temporary: true)
        #expect(delivery.failed == 0)
        #expect(delivery.items.first?.url.lastPathComponent == "text.txt")
    }

    @Test func whenStorageCantBeWrittenTheFileCountsAsFailed() throws {
        // A storage root that is a file: neither the copy nor writing its data can work.
        let blocked = try scratch.makeFile(named: "Blocked")
        let delivery = ShortcutFiles.receive(
            [file(url: try scratch.makeFile(named: "Made.pdf"), name: "Made.pdf", data: Data([1]))],
            storage: ItemStorage(rootDirectory: blocked), isTemporary: { _ in true })
        #expect(delivery.items.isEmpty)
        #expect(delivery.failed == 1)
    }

    @Test func aTokenKnowsWhereItsFileIs() {
        let sent = URL(fileURLWithPath: "/.nofollow/Users/someone/Report.pdf")
        #expect(SecurityScopedAccess(url: sent).fileURL.path == "/Users/someone/Report.pdf")
        let plain = URL(fileURLWithPath: "/Users/someone/Report.pdf")
        #expect(SecurityScopedAccess(url: plain).fileURL == plain)
    }

    @Test func aNameCantLeaveItsItemDirectory() throws {
        let delivery = receive([file(url: nil, name: "../../Escape.txt", data: Data("x".utf8))])
        let item = try #require(delivery.items.first)
        #expect(storage.owns(item.url))
        #expect(!item.url.lastPathComponent.contains("/"))
    }

    @Test func whatCantBeReadIsCountedAndTheRestKept() throws {
        let original = try scratch.makeFile(named: "Report.pdf")
        let gone = scratch.url.appendingPathComponent("Gone.txt")
        let delivery = receive([
            file(url: gone, name: "Gone.txt"),
            file(url: original, name: "Report.pdf"),
            file(url: nil, name: "Empty"),
        ])
        #expect(delivery.items.map(\.url.lastPathComponent) == ["Report.pdf"])
        #expect(delivery.failed == 2)
    }
}
