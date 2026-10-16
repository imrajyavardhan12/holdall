import Foundation
import Testing

@testable import ShelfCore

@Suite("FileRename")
struct FileRenameTests {
    @Test(arguments: [
        ("Holiday.png", "Beach.png", "Beach.png"),
        ("Holiday.png", "  Beach.png  ", "Beach.png"),
        // The extension is kept when the user drops or changes it, so the name never lies about the bytes.
        ("Holiday.png", "Beach", "Beach.png"),
        ("Holiday.png", "Beach.jpg", "Beach.jpg.png"),
        ("Holiday.png", "Beach.final", "Beach.final.png"),
        // A different spelling of the same extension is the user's choice.
        ("Holiday.png", "Beach.PNG", "Beach.PNG"),
        ("Notes", "Ideas.txt", "Ideas.txt"),
        ("Rick Astley - Never Gonna Give You Up.webloc", "Rickroll", "Rickroll.webloc"),
    ])
    func proposedNamesAreResolved(original: String, proposed: String, expected: String) throws {
        #expect(try FileRename.resolvedName(proposed: proposed, original: original) == expected)
    }

    @Test(arguments: [
        ("", FileRename.Failure.empty),
        ("   ", .empty),
        (".", .reserved),
        ("..", .reserved),
        ("a/b", .invalidCharacter),
        ("a:b", .invalidCharacter),
        ("line\nbreak", .invalidCharacter),
        (".hidden", .hidden),
        (String(repeating: "é", count: 130), .tooLong),
    ])
    func invalidNamesAreRefused(proposed: String, failure: FileRename.Failure) {
        #expect(throws: failure) {
            try FileRename.resolvedName(proposed: proposed, original: "Holiday.png")
        }
    }

    @Test func editableRangeExcludesTheExtension() {
        #expect(FileRename.baseNameRange(of: "Holiday.png") == NSRange(location: 0, length: 7))
        #expect(FileRename.baseNameRange(of: "archive.tar.gz") == NSRange(location: 0, length: 11))
        #expect(FileRename.baseNameRange(of: "Notes") == NSRange(location: 0, length: 5))
        #expect(FileRename.baseNameRange(of: "Café.txt") == NSRange(location: 0, length: 4))
    }

    @Test func linksAreShownWithoutTheirExtension() {
        let link = URL(fileURLWithPath: "/tmp/Disney+ Hotstar - Wikipedia.webloc")
        #expect(ShelfItem.displayName(of: link) == "Disney+ Hotstar - Wikipedia")
        #expect(ShelfItem.displayName(of: URL(fileURLWithPath: "/tmp/Server.inetloc")) == "Server")

        let file = URL(fileURLWithPath: "/tmp/Holiday.png")
        #expect(ShelfItem.displayName(of: file) == FileManager.default.displayName(atPath: file.path))
    }

    @Test func renamingEditsTheNameAsShown() {
        // A hidden extension stays hidden while editing; it is added back when the name is resolved.
        #expect(
            FileRename.editableName(fileName: "Disney+ Hotstar.webloc", displayName: "Disney+ Hotstar")
                == "Disney+ Hotstar")
        #expect(FileRename.editableName(fileName: "Holiday.png", displayName: "Holiday.png") == "Holiday.png")
        #expect(FileRename.editableName(fileName: "Holiday.png", displayName: "Holiday") == "Holiday")
        // A display name that differs in other ways (localized folders, "/" shown for ":") edits the real name.
        #expect(FileRename.editableName(fileName: "a:b.txt", displayName: "a/b.txt") == "a:b.txt")
    }
}

@Suite("ItemStorage rename")
struct ItemStorageRenameTests {
    let scratch: TemporaryDirectory
    let storage: ItemStorage

    init() throws {
        scratch = try TemporaryDirectory()
        storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
    }

    @Test func ownedFileIsRenamedInPlace() throws {
        let original = try storage.writeText("Shopping list")
        let renamed = try storage.rename(original, to: "Groceries")

        #expect(renamed.lastPathComponent == "Groceries.txt")
        #expect(renamed.deletingLastPathComponent() == original.deletingLastPathComponent())
        #expect(try String(contentsOf: renamed, encoding: .utf8) == "Shopping list")
        #expect(!FileManager.default.fileExists(atPath: original.path))
    }

    @Test func changingOnlyTheCaseWorks() throws {
        let original = try storage.writeText("shopping")
        let renamed = try storage.rename(original, to: "SHOPPING.txt")

        #expect(renamed.lastPathComponent == "SHOPPING.txt")
        let names = try FileManager.default.contentsOfDirectory(atPath: renamed.deletingLastPathComponent().path)
        #expect(names == ["SHOPPING.txt"])
    }

    @Test func renamedLinksKeepTheirHiddenExtension() throws {
        let link = try #require(URL(string: "https://example.com"))
        let renamed = try storage.rename(try storage.writeWebLink(link, title: "Example"), to: "My Example")

        #expect(renamed.lastPathComponent == "My Example.webloc")
        #expect(try renamed.resourceValues(forKeys: [.hasHiddenExtensionKey]).hasHiddenExtension == true)
    }

    @Test func unchangedNameIsANoOp() throws {
        let original = try storage.writeText("Shopping list")
        #expect(try storage.rename(original, to: "Shopping list.txt") == original)
    }

    @Test func filesOutsideStorageAreNeverRenamed() throws {
        let userFile = try scratch.makeFile(named: "Report.pdf")
        #expect(throws: FileRename.Failure.notOwned) {
            try storage.rename(userFile, to: "Other")
        }
        #expect(FileManager.default.fileExists(atPath: userFile.path))
    }

    @Test func existingNeighbourIsNotOverwritten() throws {
        let original = try storage.writeText("one")
        let neighbour = original.deletingLastPathComponent().appendingPathComponent("two.txt")
        try Data("keep".utf8).write(to: neighbour)

        #expect(throws: FileRename.Failure.nameTaken) {
            try storage.rename(original, to: "two")
        }
        #expect(try String(contentsOf: neighbour, encoding: .utf8) == "keep")
    }
}
