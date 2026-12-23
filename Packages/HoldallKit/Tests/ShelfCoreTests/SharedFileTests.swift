import AppKit
import Testing

@testable import ShelfCore

/// One at a time, as `DroppedContentTests`: they share the system's pasteboard service.
@Suite("SharedFile", .serialized)
struct SharedFileTests {
    @Test(arguments: [
        // Where Photos put a shared picture, measured on macOS 27.
        "/Users/someone/Library/Containers/com.apple.Photos/Data/tmp/TemporaryItems/ShareKit-Exports/A/B/IMG_1.png",
        "/Users/someone/Library/Group Containers/group.com.example/Media/clip.mov",
        "/Users/someone/Pictures/Photos Library.photoslibrary/originals/0/1.heic",
        "/Users/someone/Library/Caches/com.example/export.pdf",
        "/private/var/folders/ab/cd/T/export.pdf", "/var/folders/ab/cd/T/export.pdf",
        "/tmp/export.pdf", "/private/tmp/export.pdf",
    ])
    func aFileInATemporaryOrPrivateFolderIsCopied(_ path: String) {
        #expect(SharedFile.needsCopy(URL(fileURLWithPath: path)))
    }

    /// What can't be copied, a folder or a huge file, is still of use where it is unless it is another app's own.
    @Test func onlyAnAppsOwnFolderKeepsHoldallOut() {
        #expect(
            SharedFile.isPrivate(URL(fileURLWithPath: "/Users/a/Library/Containers/com.apple.Photos/Data/tmp/1.png")))
        #expect(SharedFile.isPrivate(URL(fileURLWithPath: "/Users/a/Library/Group Containers/group.example/1.mov")))
        #expect(SharedFile.isPrivate(URL(fileURLWithPath: "/Users/a/Pictures/P.photoslibrary/originals/1.heic")))
        #expect(!SharedFile.isPrivate(URL(fileURLWithPath: "/private/tmp/Project")))
        #expect(!SharedFile.isPrivate(URL(fileURLWithPath: "/Users/a/Library/Caches/com.example/Project")))
    }

    @Test(arguments: [
        "/Users/someone/Desktop/Report.pdf", "/Volumes/Work/tmp/Report.pdf",
        "/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/Report.pdf",
        "/Users/someone/Library/CloudStorage/Drive/Report.pdf",
        "/Users/someone/Pictures/Photos Library.photoslibrary", "/Users/someone/tmp/Report.pdf",
    ])
    func aFileOfTheUsersOwnStaysWhereItIs(_ path: String) {
        #expect(!SharedFile.needsCopy(URL(fileURLWithPath: path)))
    }

    /// Whole, in pieces that fit exactly, and in pieces with some left over.
    @Test(arguments: [SharedFile.pieceSize, 50_000, 30_000])
    func filesCrossThePasteboardWholeAndInOrder(_ pieceSize: Int) throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let files = [
            SharedFile(name: "IMG 1.png", data: Data([1, 2, 3])), SharedFile(name: "empty.txt", data: Data()),
            SharedFile(name: "IMG 1.png", data: Data(repeating: 7, count: 100_000)),
        ]
        #expect(SharedFile.write(files, to: pasteboard, pieceSize: pieceSize))
        #expect(SharedFile.areOn(pasteboard))
        let read = try SharedFile.read(from: pasteboard)
        #expect(read.map(\.name) == files.map(\.name))
        #expect(read.map { Data($0.pieces.joined()) } == files.map { Data($0.pieces.joined()) })
        #expect(throws: SharedFile.Incomplete.self) { try SharedFile.read(from: pasteboard, limit: 100_002) }
    }

    @Test func aShareWithAnythingMissingIsRefused() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let files = [
            SharedFile(name: "a.mov", data: Data([1, 2, 3, 4])), SharedFile(name: "b.mov", data: Data([5, 6, 7, 8])),
        ]
        #expect(SharedFile.write(files, to: pasteboard, pieceSize: 2))
        let items = try #require(pasteboard.pasteboardItems).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        // Without a file's last piece, its first (the rest must not be taken for the end of the file before), or a file.
        for missing in [[0], [1], [2], [3], [0, 1], [2, 3]] {
            pasteboard.clearContents()
            for (index, item) in items.enumerated() where !missing.contains(index) {
                let copy = NSPasteboardItem()
                for (type, data) in item { copy.setData(data, forType: type) }
                pasteboard.writeObjects([copy])
            }
            #expect(throws: SharedFile.Incomplete.self) { try SharedFile.read(from: pasteboard) }
        }
    }

    @Test func moreThanWasDeclaredIsRefusedBeforeItIsAllRead() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(SharedFile.write([SharedFile(name: "a", data: Data([1]))], to: pasteboard))
        let extra = NSPasteboardItem()
        extra.setData(Data([2, 3]), forType: SharedFile.dataType)
        pasteboard.writeObjects([extra])
        #expect(throws: SharedFile.Incomplete.self) { try SharedFile.read(from: pasteboard) }
    }

    /// Files in an app's own folder, and the same files out of one.
    @Test(arguments: [true, false])
    func aShareIsCopiedWhenItFits(isPrivate: Bool) throws {
        let scratch = try TemporaryDirectory()
        let folder = scratch.url.appendingPathComponent(isPrivate ? "Library/Containers/example" : "Exports")
        let project = folder.appendingPathComponent("Project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let files = [("a.mov", 60), ("b.mov", 40), ("c.mov", 41)].map { name, size in
            (url: folder.appendingPathComponent(name), data: Data(repeating: 1, count: size))
        }
        for file in files { try file.data.write(to: file.url) }
        func copies(_ urls: [URL]) throws -> [SharedFile]? { try SharedFile.copies(of: urls, limit: 100) }

        let copied = try #require(try copies([files[0].url, files[1].url]))
        #expect(copied.map(\.name) == ["a.mov", "b.mov"])
        #expect(copied.map(\.pieces) == [[files[0].data], [files[1].data]])
        let tooLarge = [files[0].url, files[2].url]
        // Refused for the folder before the files ahead of it are read: they can be of any size.
        let withFolder = tooLarge + [project]
        if isPrivate {
            #expect(throws: SharedFile.Refusal.tooLarge) { try copies(tooLarge) }
            #expect(throws: SharedFile.Refusal.unreadable) { try copies(withFolder) }
        } else {
            // The files themselves will do.
            #expect(try copies(tooLarge)?.count == nil)
            #expect(try copies(withFolder)?.count == nil)
        }
    }

    @Test func aSharedFileIsStoredWhole() throws {
        let scratch = try TemporaryDirectory()
        let storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
        let file = SharedFile(name: "a/b.mov", pieces: [Data([1, 2]), Data([3])])
        let url = try storage.store(file)
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
        #expect(storage.owns(url))
        #expect(try Data(contentsOf: storage.store(SharedFile(name: "empty", data: Data()))).isEmpty)
    }

    @Test func eachShareHasAPasteboardOfItsOwn() {
        let shares = SharePasteboard(extensionID: "com.example.Holdall.Share")
        let (one, other, service) = (shares.make(), shares.make(), NSPasteboard.withUniqueName())
        defer { [one, other, service].forEach { $0.releaseGlobally() } }
        #expect(one.name != other.name)
        #expect(shares.isShare(one) && shares.isShare(other))
        #expect(!shares.isShare(service))
        #expect(!SharePasteboard(extensionID: "com.example.Holdall.dev.Share").isShare(one))
    }

    @Test func anythingElseIsNotAFileToCopy() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(!SharedFile.areOn(pasteboard))
        pasteboard.writeObjects([URL(fileURLWithPath: "/Users/someone/Desktop/Report.pdf") as NSURL])
        #expect(!SharedFile.areOn(pasteboard))
        #expect(throws: SharedFile.Incomplete.self) { try SharedFile.read(from: pasteboard) }
    }
}
