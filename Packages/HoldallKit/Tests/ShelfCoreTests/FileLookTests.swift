import Foundation
import Testing

@testable import ShelfCore

@Suite("FileLook")
struct FileLookTests {
    @Test func aFileIsNoFolderAndSaysWhenItChanged() throws {
        let directory = try TemporaryDirectory()
        let look = try #require(try FileLook.read(try directory.makeFile(named: "a.txt")))
        #expect(!look.isFolder)
        #expect(look.customIcon == nil)
        #expect(look.changed != nil)
    }

    @Test func aNameBeforeTheLookArrivesDoesNotConsultFinder() throws {
        let directory = try TemporaryDirectory()
        let url = try directory.makeFile(named: "one:two.txt")
        // Finder translates the colon to a slash. Before a read finishes we have only the file name.
        #expect(ShelfItem.displayName(of: url) == "one:two.txt")
        let look = try #require(try FileLook.read(url))
        try FileManager.default.removeItem(at: url)
        #expect(look.displayName == "one/two.txt")
    }

    @Test func aFolderIsOneAndAPackageIsNot() throws {
        let directory = try TemporaryDirectory()
        let folder = directory.url.appendingPathComponent("Project", isDirectory: true)
        let app = directory.url.appendingPathComponent("Tool.app", isDirectory: true)
        for url in [folder, app] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        #expect(try FileLook.read(folder)?.isFolder == true)
        #expect(try FileLook.read(app)?.isFolder == false)
    }

    @Test func aMissingFileHasNoLook() throws {
        #expect(try FileLook.read(URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).txt")) == nil)
    }

    @Test func readsTheIconHoldallDrew() throws {
        let directory = try TemporaryDirectory()
        let file = try directory.makeFile(named: "Page.webloc")
        try CustomIconKind.preview.record(on: file)
        #expect(try FileLook.read(file)?.customIcon == .preview)
    }

    @Test func aChangeIsSeenThroughAURLAskedBefore() throws {
        let directory = try TemporaryDirectory()
        let file = try directory.makeFile(named: "a.txt")
        let past = Date(timeIntervalSinceNow: -3600)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        // The shelf's own URL, which keeps what it was asked.
        _ = try file.resourceValues(forKeys: [.contentModificationDateKey, .attributeModificationDateKey])
        let before = try #require(try FileLook.read(file)?.changed)
        try CustomIconKind.icon.record(on: file)
        let after = try #require(try FileLook.read(file))
        // Recording an icon changes the attributes, not the content: still a change.
        #expect(after.changed.map { $0 > before } == true)
        #expect(after.customIcon == .icon)
    }

    @Test func tellsAVolumeThatCantBeReachedFromAFileThatIsntThere() {
        #expect(FileLook.isUnreachable(POSIXError(.ETIMEDOUT)))
        #expect(
            FileLook.isUnreachable(
                CocoaError(.fileReadUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOTCONN) as NSError])))
        #expect(!FileLook.isUnreachable(CocoaError(.fileReadNoSuchFile)))
        #expect(!FileLook.isUnreachable(POSIXError(.ENOENT)))
        #expect(!FileLook.isUnreachable(POSIXError(.EPERM)))
        // One bad file on a disk that otherwise answers.
        #expect(!FileLook.isUnreachable(POSIXError(.EIO)))
    }
}
