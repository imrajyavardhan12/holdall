import Foundation
import Testing

@testable import ShelfCore

/// `TemporaryDirectory` is in the folder macOS empties, so its files are temporary here as they are in use.
@Suite("DroppedFiles")
struct DroppedFilesTests {
    let scratch: TemporaryDirectory
    let storage: ItemStorage

    init() throws {
        scratch = try TemporaryDirectory()
        storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
    }

    @Test(arguments: [
        "/var/folders/ab/cd/T/TemporaryItems/NSIRD_screencaptureui_x/Screenshot.png",
        "/private/var/folders/ab/cd/C/Cached.png",
    ])
    func whatMacOSDeletesIsTemporary(path: String) {
        #expect(DroppedFiles.isTemporary(URL(fileURLWithPath: path)))
    }

    @Test(arguments: [
        "/Users/someone/Desktop/Screenshot.png", "/tmp/Notes.txt", "/private/tmp/Notes.txt",
        "/Volumes/Backup/var/folders/Report.pdf", "/Users/someone/var/folders/Report.pdf",
    ])
    func filesPutSomewhereAreNot(path: String) {
        #expect(!DroppedFiles.isTemporary(URL(fileURLWithPath: path)))
    }

    @Test func onlyLinksAndTemporaryFilesNeedTheDisk() {
        let report = URL(fileURLWithPath: "/Users/someone/Report.pdf")
        #expect(!DroppedFiles.needReading([report]))
        #expect(DroppedFiles.needReading([report, URL(fileURLWithPath: "/Users/someone/Page.webloc")]))
        #expect(DroppedFiles.needReading([report, URL(fileURLWithPath: "/var/folders/ab/cd/T/Shot.png")]))
    }

    @Test func aTemporaryFileOutlivesItsOriginal() async throws {
        let shot = try scratch.makeFile(named: "Screenshot 2026-12-27 at 8.04.08\u{202F}AM.png", contents: "pixels")
        let taken = await DroppedFiles.take([shot], into: storage)
        // Left where it is: it belongs to the app that made it.
        #expect(FileManager.default.fileExists(atPath: shot.path))
        try FileManager.default.removeItem(at: shot)

        let item = try #require(taken.items.first)
        #expect(taken.copyFailures.isEmpty)
        #expect(item.origin == .materialized)
        #expect(storage.owns(item.url))
        #expect(item.url.lastPathComponent == shot.lastPathComponent)
        #expect(try String(contentsOf: item.url, encoding: .utf8) == "pixels")
    }

    @Test func aTemporaryFolderIsCopiedWhole() async throws {
        let folder = scratch.url.appendingPathComponent("Export", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: folder.appendingPathComponent("Inside.txt"))
        let item = try #require(await DroppedFiles.take([folder], into: storage).items.first)
        #expect(item.origin == .materialized)
        #expect(FileManager.default.fileExists(atPath: item.url.appendingPathComponent("Inside.txt").path))
    }

    /// It may point to the user's own files, which aren't copied, or to a drive that doesn't answer.
    @Test func aTemporaryLinkGoesOnAsItself() async throws {
        let mine = scratch.url.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        let link = scratch.url.appendingPathComponent("Current")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: mine)
        let taken = await DroppedFiles.take([link], into: storage)
        #expect(taken.items.map(\.url) == [link])
        #expect(taken.items.map(\.origin) == [.userFile])
        #expect(taken.copyFailures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storage.rootDirectory.path))
    }

    @Test func aFileInsideALinkedFolderGoesOnAsItself() async throws {
        let mine = scratch.url.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine.appendingPathComponent("Report.txt"))
        let link = scratch.url.appendingPathComponent("Current")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: mine)
        let report = link.appendingPathComponent("Report.txt")
        let taken = await DroppedFiles.take([report], into: storage)
        #expect(taken.items.map(\.url) == [report])
        #expect(taken.items.map(\.origin) == [.userFile])
    }

    /// The names are the files' own, not made up from text: tools look for `.env`, never `env`.
    @Test(arguments: [".env", "a:b.png", "👨‍👩‍👧.png", "Notes ", "Shot\u{202F}AM.png"])
    func aCopyKeepsTheFilesName(name: String) async throws {
        let file = try scratch.makeFile(named: name)
        let item = try #require(await DroppedFiles.take([file], into: storage).items.first)
        #expect(item.origin == .materialized)
        #expect(item.url.lastPathComponent == name)
    }

    @Test func aMixedDropKeepsItsOrder() async throws {
        let shot = try scratch.makeFile(named: "Shot.png")
        let mine = URL(fileURLWithPath: "/Users/someone/Report.pdf")
        let other = try scratch.makeFile(named: "Other.png")
        let taken = await DroppedFiles.take([shot, mine, other], into: storage)
        #expect(taken.items.map(\.url.lastPathComponent) == ["Shot.png", "Report.pdf", "Other.png"])
        #expect(taken.items.map(\.origin) == [.materialized, .userFile, .materialized])
        #expect(taken.items[1].url == mine)
    }

    @Test func aFileThatCannotBeCopiedGoesOnAsItself() async throws {
        let gone = scratch.url.appendingPathComponent("Gone.png")
        let taken = await DroppedFiles.take([gone], into: storage)
        #expect(taken.items.map(\.url) == [gone])
        #expect(taken.items.map(\.origin) == [.userFile])
        #expect(taken.copyFailures.count == 1)
    }

    @Test func aCopyThatFailsLeavesNothingBehind() throws {
        let gone = scratch.url.appendingPathComponent("Gone.png")
        #expect(throws: CocoaError.self) { try storage.store(copyOf: gone, named: "Gone.png") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.rootDirectory.path).isEmpty)
    }

    /// A drive that stops answering holds up neither the temporary file's copy nor the drop.
    @Test func aFileThatDoesNotAnswerIsKeptByPath() async throws {
        let shot = try scratch.makeFile(named: "Shot.png")
        let stuck = URL(fileURLWithPath: "/Volumes/Server/Page.webloc")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let taken = await DroppedFiles.take([stuck, shot], into: storage, readingFor: .milliseconds(100)) { _ in
            release.wait()
        }
        #expect(taken.items.map(\.origin) == [.userFile, .materialized])
        #expect(taken.items.first?.url == stuck)
    }
}
