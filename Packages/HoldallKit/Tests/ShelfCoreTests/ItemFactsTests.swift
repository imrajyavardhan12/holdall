import Foundation
import Testing
import UniformTypeIdentifiers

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
        let facts = try ItemFacts.read(file, cancellation: .never)
        #expect(facts.byteCount == 5)
        #expect(facts.pixelSize == nil && facts.childCount == nil && facts.linkURL == nil)
    }

    @Test func aChangeIsSeenThroughAURLAskedBefore() throws {
        // Values a URL cached when asked before aren't cleared off the main thread, where facts are read.
        let directory = try TemporaryDirectory()
        let file = try directory.makeFile(named: "grows.txt", contents: "hello")
        _ = try file.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
        _ = try ItemFacts.read(file, cancellation: .never)
        try Data("hello, world".utf8).write(to: file)
        #expect(try ItemFacts.read(file, cancellation: .never).byteCount == 12)
    }

    @Test func kindIsReadWithTheFacts() throws {
        // The list's "kind" line asks the disk, so it comes with the other facts, off the main thread.
        let directory = try TemporaryDirectory()
        let file = try directory.makeFile(named: "notes.txt", contents: "hello")
        let kind = try #require(try ItemFacts.read(file, cancellation: .never).kind)
        #expect(!kind.isEmpty)
        let folder = try ItemFacts.read(directory.url, cancellation: .never)
        #expect(folder.kind?.isEmpty == false && folder.kind != kind)
        // Read, it's preferred to the one guessed from the name; until then the guess shows.
        #expect(ItemFacts(kind: "Read").detail(kind: "Guessed") == "Read")
        #expect(ItemFacts().detail(kind: "Guessed") == "Guessed")
    }

    @Test func kindIsGuessedFromTheNameWithoutTheDisk() {
        // Shown at once, before the facts: a folder's size can take minutes to add up.
        let missing = URL(fileURLWithPath: "/nonexistent/Holiday.png")
        #expect(ItemFacts.guessedKind(of: missing, isFolder: false) == UTType.png.localizedDescription)
        #expect(ItemFacts.guessedKind(of: URL(fileURLWithPath: "/nonexistent/Projects"), isFolder: true) == "Folder")
        #expect(ItemFacts.guessedKind(of: URL(fileURLWithPath: "/nonexistent/README"), isFolder: false) == "Document")
        #expect(ItemFacts.guessedKind(of: URL(fileURLWithPath: "/nonexistent/a.zzqq"), isFolder: false) == "Document")
        #expect(
            ItemFacts.guessedKind(of: URL(fileURLWithPath: "/nonexistent/Tool.app"), isFolder: false) == "Application")
        // The guess may be worded otherwise than Finder ("Text", then "Plain Text Document"), but never blank.
        #expect(!ItemFacts.guessedKind(of: URL(fileURLWithPath: "/nonexistent/a.txt"), isFolder: false).isEmpty)
        #expect(ItemFacts.capitalized("text") == "Text")
        #expect(ItemFacts.capitalized("web internet location") == "Web internet location")
        for kept in ["iMovie project", "macOS disk image", "tvOS app", "PNG image", ""] {
            #expect(ItemFacts.capitalized(kept) == kept)
        }
    }

    @Test func foldersReportVisibleChildrenAndTotalSize() throws {
        let directory = try TemporaryDirectory()
        let folder = directory.url.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data("de".utf8).write(to: folder.appendingPathComponent("b.txt"))
        try Data("hidden".utf8).write(to: folder.appendingPathComponent(".DS_Store"))

        let facts = try ItemFacts.read(folder, cancellation: .never)
        // Hidden files count toward the size, as in Finder, but not as visible items.
        #expect(facts.childCount == 2)
        #expect(facts.byteCount == 11)
    }

    @Test func imagesReportPixelSize() throws {
        let directory = try TemporaryDirectory()
        let image = directory.url.appendingPathComponent("photo.png")
        try ImageFixture.data(type: .png, sizes: [(1024, 768)]).write(to: image)
        #expect(try ItemFacts.read(image, cancellation: .never).pixelSize == PixelSize(width: 1024, height: 768))
    }

    @Test func linkFilesReportTheirAddress() throws {
        let directory = try TemporaryDirectory()
        let storage = ItemStorage(rootDirectory: directory.url)
        let page = try #require(URL(string: "https://en.wikipedia.org/wiki/Disney%2B_Hotstar"))
        let file = try storage.writeWebLink(page, title: "Disney+ Hotstar - Wikipedia")
        #expect(try ItemFacts.read(file, cancellation: .never).linkURL == page)

        let broken = try directory.makeFile(named: "Broken.webloc", contents: "not a plist")
        #expect(try ItemFacts.read(broken, cancellation: .never).linkURL == nil)
    }

    @Test func aCancelledReadOfAFolderStops() throws {
        let directory = try TemporaryDirectory()
        _ = try directory.makeFile(named: "a.txt", contents: "abc")
        #expect(throws: CancellationError.self) {
            try ItemFacts.read(directory.url, cancellation: Cancellation { true })
        }
    }

    @Test func aCancelledReadStopsBeforeLookingCloser() throws {
        // Sizing these never checks for cancellation (nothing to scan); listing the folder or opening the image
        // must not happen anyway.
        let directory = try TemporaryDirectory()
        let empty = directory.url.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        let image = directory.url.appendingPathComponent("photo.png")
        try ImageFixture.data(type: .png, sizes: [(16, 16)]).write(to: image)
        for url in [empty, image] {
            #expect(throws: CancellationError.self) { try ItemFacts.read(url, cancellation: Cancellation { true }) }
        }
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
        // In the host too, shown like any other site: lowercased, without "www.".
        let host = ItemFacts(linkURL: URL(string: "https://WWW.pay%E2%80%8Bpal.com/"))
        #expect(host.summary == "pay%e2%80%8bpal.com")
        // A lookalike written with escapes shows as browsers show it, in its ASCII (punycode) form.
        let lookalike = ItemFacts(linkURL: URL(string: "https://p%D0%B0ypal.com/login"))
        #expect(lookalike.summary == "xn--pypal-4ve.com")
        #expect(lookalike.detail(kind: "") == "xn--pypal-4ve.com/login")
        // A host that doesn't decode shows encoded, once.
        let undecodable = ItemFacts(linkURL: URL(string: "https://%FFexample.com/page"))
        #expect(undecodable.summary == "%ffexample.com")
        #expect(undecodable.detail(kind: "") == "%ffexample.com/page")
        // Ordinary escapes (spaces, accented letters) are still shown decoded.
        let accented = ItemFacts(linkURL: URL(string: "https://example.com/caf%C3%A9%20menu"))
        #expect(accented.detail(kind: "") == "example.com/café menu")
        // Escaped delimiters keep the path encoded: decoded, it would show segments, a query or a fragment the
        // link doesn't have.
        let delimiters = ItemFacts(linkURL: URL(string: "https://trusted.com/a%2F..%2Fb%3Fx%23y"))
        #expect(delimiters.detail(kind: "") == "trusted.com/a%2F..%2Fb%3Fx%23y")
        let escapedEscape = ItemFacts(linkURL: URL(string: "https://example.com/caf%25C3%25A9"))
        #expect(escapedEscape.detail(kind: "") == "example.com/caf%25C3%25A9")
        let dotSegments = ItemFacts(linkURL: URL(string: "https://trusted.com/%2E%2E/evil"))
        #expect(dotSegments.detail(kind: "") == "trusted.com/%2E%2E/evil")
        let backslashes = ItemFacts(linkURL: URL(string: "https://trusted.com/a%5C..%5Cb"))
        #expect(backslashes.detail(kind: "") == "trusted.com/a%5C..%5Cb")
        // A path that doesn't decode shows encoded, not as nothing.
        let undecodablePath = ItemFacts(linkURL: URL(string: "https://trusted.com/a%FFb/delete-account"))
        #expect(undecodablePath.detail(kind: "") == "trusted.com/a%FFb/delete-account")
        // So do lookalikes of delimiters: "∕..∕" would read as a climb up the path.
        let lookalikes = ItemFacts(linkURL: URL(string: "https://trusted.com/%E2%88%95..%E2%88%95x"))
        #expect(lookalikes.detail(kind: "") == "trusted.com/%E2%88%95..%E2%88%95x")
        let fullwidth = ItemFacts(linkURL: URL(string: "https://trusted.com/a%EF%BC%8Fb%EF%BC%9Fc"))
        #expect(fullwidth.detail(kind: "") == "trusted.com/a%EF%BC%8Fb%EF%BC%9Fc")
        // Words in any script still read as words.
        let tokyo = ItemFacts(linkURL: URL(string: "https://ja.wikipedia.org/wiki/%E6%9D%B1%E4%BA%AC"))
        #expect(tokyo.detail(kind: "") == "ja.wikipedia.org/wiki/東京")
    }

    @Test func addressesShowPortsOtherThanTheDefault() {
        let service = ItemFacts(linkURL: URL(string: "https://trusted.com:8443/admin"))
        #expect(service.summary == "trusted.com:8443")
        #expect(service.detail(kind: "") == "trusted.com:8443/admin")
        let usual = ItemFacts(linkURL: URL(string: "https://example.com:443/page"))
        #expect(usual.detail(kind: "") == "example.com/page")
        let plain = ItemFacts(linkURL: URL(string: "http://example.com:80/"))
        #expect(plain.detail(kind: "") == "example.com")
        let local = ItemFacts(linkURL: URL(string: "http://[::1]:8080/admin"))
        #expect(local.detail(kind: "") == "[::1]:8080/admin")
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
