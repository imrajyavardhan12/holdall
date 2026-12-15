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
        // Escaped delimiters stay encoded: decoded, the host would read as another site, or parse as one.
        ("https://trusted.com%2Fevil.com/", "trusted.com%2fevil.com"),
        ("https://trusted.com%40evil.com/", "trusted.com%40evil.com"),
        ("https://trusted.com%23%C3%A4.evil.com/", "trusted.com%23%c3%a4.evil.com"),
        ("https://%C3%A4%40trusted.com/", "%c3%a4%40trusted.com"),
        ("https://%C3%A4.trusted.com%3A443/", "%c3%a4.trusted.com%3a443"),
        ("https://trusted.com%5C%C3%A4.evil.com/", "trusted.com%5c%c3%a4.evil.com"),  // "\" acts as "/".
        ("https://trusted.com%3Fevil.com/", "trusted.com%3fevil.com"),
        ("https://%2541.com/", "%2541.com"),  // Decoded once, it would read as another escape.
        ("https://trusted.com%20evil.com/", "trusted.com%20evil.com"),
        ("https://%5B%C3%A4%5D.com/", "%5b%c3%a4%5d.com"),
        ("https://a%7Cb%5Ec%3Cd%3E.com/", "a%7cb%5ec%3cd%3e.com"),
        // Bracketed hosts keep their brackets: IPv6 addresses as browsers show them, and names that only look
        // like a site without them.
        ("https://[::1]:8080/admin", "[::1]"),
        ("https://[FE80::1]/", "[fe80::1]"),
        ("https://[paypal.com]/login", "[paypal.com]"),
        ("https://[v1.paypal.com]/", "[v1.paypal.com]"),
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
    private func item(_ path: String) -> ShelfItem {
        let url = URL(fileURLWithPath: path)
        let key = ShelfItem.isLinkFile(url) ? "https://example.com/a" : nil
        return ShelfItem(url: url, origin: .userFile, linkKey: key)
    }

    @Test func newItemsAreAdded() {
        let sorted = Duplicates.sort(
            [item("/x/one.txt"), item("/x/a.webloc")], onShelf: [], links: [:])
        #expect(sorted.fresh.map(\.url.lastPathComponent) == ["one.txt", "a.webloc"])
        #expect(sorted.links.count == 1)
        #expect(sorted.repeated.isEmpty)
    }

    @Test func theSameFileIsHeldOnce() {
        let existing = item("/x/one.txt")
        let sorted = Duplicates.sort(
            [item("/x/./one.txt"), item("/x/two.txt"), item("/x/two.txt")], onShelf: [existing], links: [:])
        #expect(sorted.fresh.map(\.url.lastPathComponent) == ["two.txt"])
        #expect(sorted.repeated == [existing.id])

        // `/private/tmp` and `/tmp` refer to the same file without touching the disk.
        let tempExisting = item("/tmp/same.txt")
        let tempSorted = Duplicates.sort(
            [item("/private/tmp/same.txt")], onShelf: [tempExisting], links: [:])
        #expect(tempSorted.fresh.isEmpty)
        #expect(tempSorted.repeated == [tempExisting.id])
    }

    @Test func linksToTheSameAddressAreHeldOnce() {
        let existing = item("/x/a.webloc")
        let links = [existing.linkKey!: existing.id]
        // Another file, same address: a repeat of the link already on the shelf.
        let sorted = Duplicates.sort([item("/y/a2.webloc")], onShelf: [existing], links: links)
        #expect(sorted.fresh.isEmpty)
        #expect(sorted.repeated == [existing.id])

        // Two files with one address in the same drop: the first is kept.
        let batch = Duplicates.sort(
            [item("/y/a.webloc"), item("/z/a2.webloc")], onShelf: [], links: [:])
        #expect(batch.fresh.map(\.url.path) == ["/y/a.webloc"])
    }

    @Test func restoredLinksAreComparedWithoutReadingTheirFilesAgain() throws {
        let scratch = try TemporaryDirectory()
        let storage = ItemStorage(rootDirectory: scratch.url)
        let link = try #require(URL(string: "https://example.com"))
        let items = try ["First", "Second"].map {
            ShelfItem(url: try storage.writeWebLink(link, title: $0), origin: .materialized)
        }
        let archive = RecentShelfArchive(fileURL: scratch.url.appendingPathComponent("shelves.json"), policy: .plain)
        let saved = try #require(try archive.archive(items: items))
        let restored = RecentShelfArchive.resolve(saved, policy: .plain, mounts: false)
        for item in items { try FileManager.default.removeItem(at: item.url) }

        let sorted = Duplicates.sort(restored.items, onShelf: [], links: [:])
        #expect(sorted.fresh.map(\.id) == [items[0].id])
        #expect(sorted.links[LinkIdentity.key(for: link)] == items[0].id)
    }

    @Test func isLinkFileMatchesExtensionsCaseInsensitively() {
        #expect(ShelfItem.isLinkFile(URL(fileURLWithPath: "/x/page.webloc")))
        #expect(ShelfItem.isLinkFile(URL(fileURLWithPath: "/x/PAGE.WEBLOC")))
        #expect(ShelfItem.isLinkFile(URL(fileURLWithPath: "/x/mail.InetLoc")))
        #expect(!ShelfItem.isLinkFile(URL(fileURLWithPath: "/x/.webloc")))
        #expect(!ShelfItem.isLinkFile(URL(fileURLWithPath: "/x/photo.png")))
        #expect(!ShelfItem.isLinkFile(URL(fileURLWithPath: "/")))
        #expect(Duplicates.comparablePath(of: URL(fileURLWithPath: "/private/var/a/x/../b/./c")) == "/var/a/b/c")
    }
}
