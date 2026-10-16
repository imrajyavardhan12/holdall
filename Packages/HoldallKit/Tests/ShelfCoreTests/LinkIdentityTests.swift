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

@Suite("LinkDestination")
struct LinkDestinationTests {
    @Test func onlyRedirectsToAnotherSiteAreWorthShowing() throws {
        let short = try #require(URL(string: "https://t.co/abc"))
        let article = try #require(URL(string: "https://www.example.com/agents"))
        #expect(LinkDestination.isWorthRecording(article, for: short))
        // Same site: http to https, "www.", a trailing slash. The dropped address already says where it goes.
        let page = try #require(URL(string: "http://example.com/agents"))
        #expect(!LinkDestination.isWorthRecording(article, for: page))
        #expect(!LinkDestination.isWorthRecording(page, for: page))
    }

    @Test func destinationIsRecordedOnTheFile() throws {
        let directory = try TemporaryDirectory()
        let file = try directory.makeFile(named: "Agents.webloc")
        #expect(LinkDestination.recorded(on: file) == nil)

        let article = try #require(URL(string: "https://example.com/news/a%20story?id=1"))
        try LinkDestination.record(article, on: file)
        #expect(LinkDestination.recorded(on: file) == article)
    }
}
