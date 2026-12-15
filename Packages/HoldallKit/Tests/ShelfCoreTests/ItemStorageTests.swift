import Foundation
import Testing

@testable import ShelfCore

@Suite("ItemStorage")
struct ItemStorageTests {
    let scratch: TemporaryDirectory
    let storage: ItemStorage

    init() throws {
        scratch = try TemporaryDirectory()
        storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
    }

    @Test func textIsWrittenUnderItsFirstLine() throws {
        let url = try storage.writeText("\n  Shopping list  \nmilk\neggs")
        #expect(url.lastPathComponent == "Shopping list.txt")
        #expect(try String(contentsOf: url, encoding: .utf8) == "\n  Shopping list  \nmilk\neggs")
    }

    @Test func blankTextFallsBackToGenericName() throws {
        #expect(ItemStorage.fileName(fromText: "   \n\t ") == "Text")
    }

    @Test func longFirstLineIsTruncated() {
        let name = ItemStorage.fileName(fromText: String(repeating: "a", count: 200))
        #expect(name.count == 40)
    }

    @Test(arguments: [
        ("a/b:c", "a-b-c"),
        ("..hidden", "hidden"),
        ("trailing dots...", "trailing dots"),
        ("///", "---"),
        ("", "Fallback"),
    ])
    func unsafeCharactersAreReplaced(input: String, expected: String) {
        #expect(ItemStorage.sanitizedFileName(input, fallback: "Fallback") == expected)
    }

    @Test func imagesUseTheirTypesExtension() throws {
        let url = try storage.writeImage(Data([0x89, 0x50, 0x4E, 0x47]), type: .png)
        #expect(url.pathExtension == "png")
        #expect(try Data(contentsOf: url) == Data([0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func webLinksBecomeWeblocFiles() throws {
        let link = try #require(URL(string: "https://example.com/page?q=1"))
        let url = try storage.writeWebLink(link)
        #expect(url.lastPathComponent == "example.com.webloc")

        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        let dictionary = try #require(plist as? [String: String])
        #expect(dictionary["URL"] == "https://example.com/page?q=1")
        // Like links saved from a browser: Finder shows the title without ".webloc".
        #expect(try url.resourceValues(forKeys: [.hasHiddenExtensionKey]).hasHiddenExtension == true)
    }

    @Test func webLinksAreNamedAfterThePageTitleWhenKnown() throws {
        let link = try #require(URL(string: "https://www.example.com/watch?v=1"))
        #expect(
            ItemStorage.webLinkFileName(for: link, title: "Coding on the go: Claude")
                == "Coding on the go- Claude.webloc")
        #expect(ItemStorage.webLinkFileName(for: link, title: "   ") == "www.example.com.webloc")
        #expect(ItemStorage.webLinkFileName(for: link, title: nil) == "www.example.com.webloc")
        #expect(ItemStorage.webLinkFileName(for: link, title: String(repeating: "t", count: 300)).count == 80 + 7)
    }

    @Test func eachItemGetsItsOwnDirectory() throws {
        let first = try storage.writeText("same")
        let second = try storage.writeText("same")
        #expect(first != second)
        #expect(first.lastPathComponent == second.lastPathComponent)
    }

    @Test func ownershipIsLimitedToTheStorageRoot() throws {
        let owned = try storage.writeText("mine")
        let foreign = try scratch.makeFile(named: "elsewhere.txt")
        #expect(storage.owns(owned))
        #expect(!storage.owns(foreign))
        #expect(!storage.owns(storage.rootDirectory))
        let outside = storage.rootDirectory.appendingPathComponent("../elsewhere.txt")
        #expect(!storage.owns(outside))
    }
}
