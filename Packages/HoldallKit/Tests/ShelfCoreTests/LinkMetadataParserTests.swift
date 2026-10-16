import Foundation
import Testing

@testable import ShelfCore

@Suite("LinkMetadataParser")
struct LinkMetadataParserTests {
    private let page = URL(string: "https://www.example.com/watch?v=abc")!

    @Test func readsOpenGraphTags() {
        let html = """
            <html><head>
            <title>Fallback title</title>
            <meta property="og:title" content="Coding on the go with Claude Code">
            <meta property="og:image" content="https://i.example.com/vi/abc/maxresdefault.jpg">
            <link rel="icon" href="/favicon-32.png">
            </head><body><meta property="og:title" content="ignored, not in head"></body></html>
            """
        let metadata = LinkMetadataParser.parse(html: html, pageURL: page)
        #expect(metadata.title == "Coding on the go with Claude Code")
        #expect(metadata.imageURL?.absoluteString == "https://i.example.com/vi/abc/maxresdefault.jpg")
        #expect(metadata.iconURL?.absoluteString == "https://www.example.com/favicon-32.png")
    }

    @Test func fallsBackToTwitterCardsAndTheTitleElement() {
        let html = """
            <head><TITLE> Plain &amp; Simple </TITLE>
            <meta name="twitter:image" content='/cards/hero.png'></head>
            """
        let metadata = LinkMetadataParser.parse(html: html, pageURL: page)
        #expect(metadata.title == "Plain & Simple")
        #expect(metadata.imageURL?.absoluteString == "https://www.example.com/cards/hero.png")
    }

    @Test func attributeOrderAndQuotingDoNotMatter() {
        let html = #"<meta content="Reversed" property=og:title><meta content=https://x.com/a.png property="og:image">"#
        let metadata = LinkMetadataParser.parse(html: html, pageURL: page)
        #expect(metadata.title == "Reversed")
        #expect(metadata.imageURL?.absoluteString == "https://x.com/a.png")
    }

    @Test func findsTagsAfterAHugeInlineScript() {
        // Regression: YouTube inlines ~770 KB of script before its Open Graph tags.
        let filler = "<script>" + String(repeating: "x", count: 800_000) + "</script>"
        let html = "<head>\(filler)<meta property=\"og:title\" content=\"Deep\"></head>"
        #expect(LinkMetadataParser.parse(html: html, pageURL: page).title == "Deep")
    }

    @Test func firstDeclarationWins() {
        let html = #"<meta property="og:title" content="First"><meta property="og:title" content="Second">"#
        #expect(LinkMetadataParser.parse(html: html, pageURL: page).title == "First")
    }

    @Test func appleTouchIconIsPreferredOverFavicon() {
        let html =
            #"<link rel="shortcut icon" href="/f.ico"><link rel="apple-touch-icon" sizes="180x180" href="/touch.png">"#
        #expect(LinkMetadataParser.parse(html: html, pageURL: page).iconURL?.path == "/touch.png")
    }

    @Test func undeclaredIconFallsBackToFaviconAtTheRoot() {
        #expect(
            LinkMetadataParser.parse(html: "<head></head>", pageURL: page).iconURL?.absoluteString
                == "https://www.example.com/favicon.ico")
    }

    @Test func nonWebImageReferencesAreRejected() {
        let html = #"<meta property="og:image" content="javascript:alert(1)">"#
        #expect(LinkMetadataParser.parse(html: html, pageURL: page).imageURL == nil)
    }

    @Test func emptyDocumentHasNoTitleOrImage() {
        let metadata = LinkMetadataParser.parse(html: "", pageURL: page)
        #expect(metadata.title == nil)
        #expect(metadata.imageURL == nil)
    }

    @Test(arguments: [
        ("Tom &amp; Jerry", "Tom & Jerry"),
        ("&quot;Quoted&quot;", "\"Quoted\""),
        ("It&#39;s", "It's"),
        ("caf&#233;", "café"),
        ("&#x1F600;", "😀"),
        ("no entities", "no entities"),
        // Decoded once: a title about HTML that shows an entity keeps it.
        ("Writing &amp;lt;div&amp;gt; by hand", "Writing &lt;div&gt; by hand"),
        ("AT&amp;T &AMP; friends", "AT&T & friends"),
        ("&unknown; stays", "&unknown; stays"),
        ("Fish & chips", "Fish & chips"),
    ])
    func entitiesAreDecoded(input: String, expected: String) {
        #expect(LinkMetadataParser.decodeEntities(input) == expected)
    }
}
