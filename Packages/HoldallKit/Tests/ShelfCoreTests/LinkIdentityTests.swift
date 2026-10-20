import Foundation
import Testing

@testable import ShelfCore

@Suite("LinkIdentity")
struct LinkIdentityTests {
    private func key(_ string: String) throws -> String {
        LinkIdentity.key(for: try #require(URL(string: string)))
    }

    @Test func spellingsOfTheSameAddressMatch() throws {
        #expect(
            try key("HTTPS://EN.Wikipedia.org/wiki/Salman_Khan") == key("https://en.wikipedia.org/wiki/Salman_Khan"))
        #expect(try key("https://example.com") == key("https://example.com/"))
        #expect(try key("https://example.com:443/a") == key("https://example.com/a"))
        #expect(try key("http://example.com:80/a") == key("http://example.com/a"))
    }

    @Test func differentAddressesDoNot() throws {
        // Paths are case-sensitive on most servers, and queries and fragments pick different content.
        #expect(try key("https://en.wikipedia.org/wiki/X") != key("https://en.wikipedia.org/wiki/x"))
        #expect(try key("https://www.youtube.com/watch?v=1") != key("https://www.youtube.com/watch?v=2"))
        #expect(try key("https://en.wikipedia.org/wiki/X#History") != key("https://en.wikipedia.org/wiki/X"))
        #expect(try key("https://example.com/a") != key("https://example.org/a"))
    }
}

@Suite("LinkIdentity site")
struct LinkSiteTests {
    @Test(arguments: [
        ("https://www.Example.com/a", "example.com"),
        ("https://www.münchen.de/x", "xn--mnchen-3ya.de"),  // Internationalized names in their ASCII form.
        ("https://p%D0%B0ypal.com/", "xn--pypal-4ve.com"),
        ("https://WWW.pay%E2%80%8Bpal.com/", "pay%e2%80%8bpal.com"),  // Invisible characters stay encoded.
        ("https://%FFexample.com/", "%ffexample.com"),
    ])
    func sitesAreShownAsBrowsersShowThem(address: String, site: String) throws {
        #expect(LinkIdentity.site(of: try #require(URL(string: address))) == site)
    }
}

@Suite("LinkIdentity sorting")
struct LinkSortingTests {
    let first = URL(string: "https://example.com/a")!
    let second = URL(string: "https://example.com/b")!
    let onShelfID = UUID()

    @Test func theSameLinkTwiceInOneDragIsOneNewLink() {
        // Some sources write a link in more than one form; that is not a repeat.
        let sorted = LinkIdentity.sort([first, URL(string: "HTTPS://EXAMPLE.com/a")!], onShelf: [:], loading: [])
        #expect(sorted.fresh.map(\.url) == [first])
        #expect(!sorted.hasRepeats)
    }

    @Test func linksAlreadyOnTheShelfAreRepeats() {
        let sorted = LinkIdentity.sort(
            [first, second], onShelf: [LinkIdentity.key(for: first): onShelfID], loading: [])
        #expect(sorted.fresh.map(\.url) == [second])
        #expect(sorted.alreadyOnShelf == [onShelfID])
        #expect(sorted.hasRepeats)
    }

    @Test func linksStillLoadingAreRepeatsWithNothingToPointAt() {
        let sorted = LinkIdentity.sort([first], onShelf: [:], loading: [LinkIdentity.key(for: first)])
        #expect(sorted.fresh.isEmpty)
        #expect(sorted.alreadyOnShelf.isEmpty)
        #expect(sorted.hasRepeats)
    }
}

@Suite("Duplicates")
struct DuplicatesTests {
    private func item(_ path: String) -> ShelfItem { ShelfItem(url: URL(fileURLWithPath: path), origin: .userFile) }

    /// Link addresses by file name, standing in for reading `.webloc` files.
    private let addresses = ["a.webloc": "https://example.com/a", "a2.webloc": "https://EXAMPLE.com/a"]
    private func linkKey(_ item: ShelfItem) -> String? {
        addresses[item.url.lastPathComponent].flatMap(URL.init(string:)).map(LinkIdentity.key(for:))
    }

    @Test func newItemsAreAdded() {
        let sorted = Duplicates.sort(
            [item("/x/one.txt"), item("/x/a.webloc")], onShelf: [], links: [:], linkKey: linkKey)
        #expect(sorted.fresh.map(\.url.lastPathComponent) == ["one.txt", "a.webloc"])
        #expect(sorted.links.count == 1)
        #expect(sorted.repeated.isEmpty)
    }

    @Test func theSameFileIsHeldOnce() {
        let existing = item("/x/one.txt")
        let sorted = Duplicates.sort(
            [item("/x/./one.txt"), item("/x/two.txt"), item("/x/two.txt")], onShelf: [existing], links: [:],
            linkKey: linkKey)
        #expect(sorted.fresh.map(\.url.lastPathComponent) == ["two.txt"])
        #expect(sorted.repeated == [existing.id])
    }

    @Test func linksToTheSameAddressAreHeldOnce() {
        let existing = item("/x/a.webloc")
        let links = [linkKey(existing)!: existing.id]
        // Another file, same address (spelled differently): a repeat of the link already on the shelf.
        let sorted = Duplicates.sort([item("/y/a2.webloc")], onShelf: [existing], links: links, linkKey: linkKey)
        #expect(sorted.fresh.isEmpty)
        #expect(sorted.repeated == [existing.id])

        // Two files with one address in the same drop: the first is kept.
        let batch = Duplicates.sort(
            [item("/y/a.webloc"), item("/z/a2.webloc")], onShelf: [], links: [:], linkKey: linkKey)
        #expect(batch.fresh.map(\.url.path) == ["/y/a.webloc"])
    }
}
