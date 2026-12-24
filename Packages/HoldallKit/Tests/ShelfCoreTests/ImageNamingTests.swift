import Foundation
import Testing
import UniformTypeIdentifiers

@testable import ShelfCore

@Suite("ImageNaming")
struct ImageNamingTests {
    private func name(promised: String? = nil, html: String? = nil, page: String? = nil) -> String? {
        ImageNaming.suggestedName(promisedName: promised, imageHTML: html, pageURL: page.flatMap(URL.init(string:)))
    }

    /// What Brave offers for a picture in a post on X (recorded 2026-10-16, with the picture's ID made up): the alt
    /// text is X's placeholder.
    private let postOnX = """
        <meta http-equiv="Content-Type" content="text/html;charset=UTF-8"><img alt="Image" draggable="true" \
        class="css-9pa8cd" src="https://pbs.twimg.com/media/GExAmpLe12AAbCd?format=jpg&amp;name=small">
        """

    @Test func picturesFromXAreNamedLikeTheirSourceFile() {
        let suggested = name(html: postOnX, page: "https://x.com/someone/status/1234567890/photo/1")
        #expect(suggested == "GExAmpLe12AAbCd")
        // The same name Safari gives when it saves the picture, with the extension of the bytes.
        #expect(ItemStorage.imageFileName(suggestedName: suggested, type: .jpeg) == "GExAmpLe12AAbCd.jpeg")
    }

    @Test func aNameTheSourceSuggestsWins() {
        #expect(name(promised: "IMG_2041.HEIC", html: postOnX) == "IMG_2041.HEIC")
    }

    @Test func descriptiveAltTextNamesThePicture() {
        let html = #"<img src="https://cdn.example.com/a1b2c3.jpg" alt="Sunset over the Golden Gate">"#
        #expect(name(html: html) == "Sunset over the Golden Gate")
        #expect(name(html: #"<img alt="Tom &amp; Jerry,&#10;  together" src="x.png">"#) == "Tom & Jerry, together")
        // Decoded once: text that shows an entity keeps it.
        #expect(name(html: #"<img alt="Writing &amp;lt; in HTML" src="x.png">"#) == "Writing &lt; in HTML")
    }

    @Test(arguments: ["Image", "image", " Photo ", "picture", "img", "Embedded image", "Thumbnail", "", "Image."])
    func placeholderAltTextIsSkipped(alt: String) {
        let html = #"<img alt="\#(alt)" src="https://cdn.example.com/media/golden-gate-sunset.jpg">"#
        #expect(name(html: html) == "golden-gate-sunset.jpg")
    }

    @Test func longAltTextIsCutAtAWord() throws {
        let alt = String(repeating: "A very long description of a picture ", count: 6)
        let suggested = try #require(name(html: #"<img alt="\#(alt)" src="x.jpg">"#))
        #expect(suggested.count <= ImageNaming.maximumLength)
        #expect(suggested.hasPrefix("A very long description"))
        #expect(!suggested.hasSuffix(" "))
    }

    @Test func sourceFileNamesAreReadable() {
        #expect(name(html: #"<img src="https://example.com/files/My%20Holiday.png?w=600">"#) == "My Holiday.png")
        // The first picture is the one being dragged.
        #expect(name(html: #"<img src="/a/first.gif"><img src="/b/second.gif">"#) == "first.gif")
    }

    @Test func pagesNameAPictureWithNothingElseToGoBy() {
        let page = "https://www.example.com/gallery"
        #expect(name(html: #"<img src="https://cdn.example.com/image.jpg">"#, page: page) == "Image from example.com")
        #expect(name(html: #"<img src="data:image/png;base64,iVBORw0KGgo=">"#, page: page) == "Image from example.com")
        #expect(name(page: page) == "Image from example.com")
        #expect(name() == nil)
        // An address in brackets makes a poor file name ("[fe80::1%25en0]"): nothing better than "Image".
        #expect(name(page: "https://[fe80::1%25en0]/gallery") == nil)
    }
}
