import Foundation
import Testing

@testable import ShelfCore

@Suite("ItemFacts")
struct ItemFactsTests {
    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: Reading

    @Test func filesReportTheirSize() throws {
        let directory = try TemporaryDirectory()
        let file = try directory.makeFile(named: "notes.txt", contents: "hello")
        let facts = try ItemFacts.read(file)
        #expect(facts == ItemFacts(byteCount: 5))
    }

    @Test func foldersReportVisibleChildrenAndTotalSize() throws {
        let directory = try TemporaryDirectory()
        let folder = directory.url.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data("de".utf8).write(to: folder.appendingPathComponent("b.txt"))
        try Data("hidden".utf8).write(to: folder.appendingPathComponent(".DS_Store"))

        let facts = try ItemFacts.read(folder)
        // Hidden files count toward the size, as in Finder, but not as visible items.
        #expect(facts.childCount == 2)
        #expect(facts.byteCount == 11)
    }

    @Test func imagesReportPixelSize() throws {
        let directory = try TemporaryDirectory()
        let image = directory.url.appendingPathComponent("photo.png")
        try ImageFixture.data(type: .png, sizes: [(1024, 768)]).write(to: image)
        #expect(try ItemFacts.read(image).pixelSize == PixelSize(width: 1024, height: 768))
    }

    @Test func linkFilesReportTheirAddress() throws {
        let directory = try TemporaryDirectory()
        let storage = ItemStorage(rootDirectory: directory.url)
        let page = try #require(URL(string: "https://en.wikipedia.org/wiki/Disney%2B_Hotstar"))
        let file = try storage.writeWebLink(page, title: "Disney+ Hotstar - Wikipedia")
        #expect(try ItemFacts.read(file).linkURL == page)

        // Where a shortened link really goes, when Holdall followed it.
        let short = try storage.writeWebLink(try #require(URL(string: "https://t.co/abc")), title: "Agents")
        let article = try #require(URL(string: "https://example.com/agents"))
        try LinkDestination.record(article, on: short)
        #expect(try ItemFacts.read(short, trustingRecordedDestination: true).destinationURL == article)

        let broken = try directory.makeFile(named: "Broken.webloc", contents: "not a plist")
        #expect(try ItemFacts.read(broken).linkURL == nil)
    }

    @Test func recordedDestinationsOnOtherFilesAreIgnored() throws {
        // A link file from elsewhere could carry a made-up destination, showing a trusted site's name for a
        // link that opens another one. Only what Holdall recorded on its own files is shown.
        let directory = try TemporaryDirectory()
        let file = try ItemStorage(rootDirectory: directory.url).writeWebLink(
            try #require(URL(string: "https://attacker.example/login")))
        try LinkDestination.record(try #require(URL(string: "https://www.paypal.com/signin")), on: file)

        let facts = try ItemFacts.read(file, trustingRecordedDestination: false)
        #expect(facts.destinationURL == nil)
        #expect(facts.summary == "attacker.example")
    }

    // MARK: Describing

    @Test func invisibleCharactersInAddressesStayEncoded() throws {
        // A right-to-left override would make the rest of the address read backwards.
        let reversed = ItemFacts(linkURL: URL(string: "https://example.com/%E2%80%AEgpj.exe"))
        #expect(reversed.detail(kind: "") == "example.com/%E2%80%AEgpj.exe")
        let newline = ItemFacts(linkURL: URL(string: "https://example.com/a%0Apaypal.com"))
        #expect(newline.detail(kind: "") == "example.com/a%0Apaypal.com")
        let zeroWidth = ItemFacts(linkURL: URL(string: "https://example.com/pay%E2%80%8Bpal"))
        #expect(zeroWidth.detail(kind: "") == "example.com/pay%E2%80%8Bpal")
        // Ordinary escapes (spaces, accented letters) are still shown decoded.
        let accented = ItemFacts(linkURL: URL(string: "https://example.com/caf%C3%A9%20menu"))
        #expect(accented.detail(kind: "") == "example.com/café menu")
    }

    @Test func linksAreDescribedByWhereTheyGo() throws {
        let facts = ItemFacts(
            byteCount: 269, linkURL: URL(string: "https://www.example.com/news/2026/a%20story/"))
        #expect(facts.summary == "example.com")
        #expect(facts.detail(kind: "Web site location") == "example.com/news/2026/a story")

        let home = ItemFacts(byteCount: 200, linkURL: URL(string: "https://en.wikipedia.org/"))
        #expect(home.summary == "en.wikipedia.org")
        #expect(home.detail(kind: "Web site location") == "en.wikipedia.org")
    }

    @Test func shortLinksAreDescribedByWhereTheyLead() throws {
        let facts = ItemFacts(
            byteCount: 200, linkURL: URL(string: "https://t.co/abc"),
            destinationURL: URL(string: "https://www.example.com/agents"))
        #expect(facts.summary == "example.com")
        #expect(facts.detail(kind: "Web site location") == "example.com/agents")
    }

    @Test func imagesShowDimensionsAndSize() {
        let facts = ItemFacts(byteCount: 698_030, pixelSize: PixelSize(width: 1024, height: 1024))
        #expect(facts.summary == "1024×1024 · \(Self.size(698_030))")
        #expect(facts.detail(kind: "PNG image") == "PNG image · 1024×1024 · \(Self.size(698_030))")
    }

    @Test func foldersShowHowManyItemsTheyHold() {
        #expect(ItemFacts(byteCount: 12_000, childCount: 3).summary == "3 items")
        #expect(ItemFacts(byteCount: 10, childCount: 1).summary == "1 item")
        #expect(ItemFacts(byteCount: 0, childCount: 0).summary == "Empty")
        #expect(
            ItemFacts(byteCount: 12_000, childCount: 3).detail(kind: "Folder")
                == "Folder · 3 items · \(Self.size(12_000))")
    }

    @Test func otherFilesShowTheirSize() {
        let facts = ItemFacts(byteCount: 23)
        #expect(facts.summary == Self.size(23))
        #expect(facts.detail(kind: "Plain Text") == "Plain Text · \(Self.size(23))")
        // Before anything is known, rows still name the kind.
        #expect(ItemFacts().summary == "")
        #expect(ItemFacts().detail(kind: "Plain Text") == "Plain Text")
        #expect(ItemFacts(byteCount: 23).detail(kind: "") == Self.size(23))
    }
}
