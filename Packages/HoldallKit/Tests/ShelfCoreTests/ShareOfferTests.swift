import Foundation
import Testing

@testable import ShelfCore

@Suite("ShareOffer")
struct ShareOfferTests {
    private let file = URL(fileURLWithPath: "/Users/someone/Desktop/Report.pdf")
    private let page = URL(string: "https://example.com/page")!

    @Test func aSharedFileIsAskedForAsAFileFirst() {
        // What a file shared from another app registered, measured on macOS 27.
        let kinds = ShareOffer.Kind.offered(by: ["public.plain-text", "public.file-url", "public.url"])
        #expect(kinds == [.fileURL, .url, .text(type: "public.plain-text")])
    }

    @Test func aPageIsALinkAndAPictureKeepsItsType() {
        #expect(ShareOffer.Kind.offered(by: ["public.url"]) == [.url])
        #expect(ShareOffer.Kind.offered(by: ["public.jpeg"]) == [.image(type: "public.jpeg")])
        #expect(ShareOffer.Kind.offered(by: ["public.utf8-plain-text"]) == [.text(type: "public.utf8-plain-text")])
        // Asked for a type it didn't register, an item gives nothing: rich text alone isn't asked for as plain.
        #expect(ShareOffer.Kind.offered(by: ["public.rtf"]).isEmpty)
        #expect(
            ShareOffer.Kind.offered(by: ["public.html", "public.plain-text"]) == [.text(type: "public.plain-text")])
        #expect(ShareOffer.Kind.offered(by: ["public.image", "public.png"]) == [.image(type: "public.png")])
        #expect(ShareOffer.Kind.offered(by: ["public.image"]) == [.image(type: "public.image")])
        #expect(ShareOffer.Kind.offered(by: ["com.example.unknown", "not a type"]).isEmpty)
    }

    @Test func aFileArrivesAsAnAddressOrItsBytes() {
        #expect(ShareOffer(loaded: .url(file), as: .fileURL) == .file(file))
        #expect(ShareOffer(loaded: .data(file.dataRepresentation), as: .fileURL) == .file(file))
        #expect(ShareOffer(loaded: .string("not a url at all"), as: .fileURL) == nil)
    }

    @Test func onlyWebAddressesAreLinks() {
        #expect(ShareOffer(loaded: .url(page), as: .url) == .link(page))
        #expect(ShareOffer(loaded: .data(page.dataRepresentation), as: .url) == .link(page))
        #expect(ShareOffer(loaded: .string(" https://example.com/page\n"), as: .url) == .link(page))
        #expect(ShareOffer(loaded: .url(URL(string: "mailto:a@example.com")!), as: .url) == nil)
        #expect(ShareOffer(loaded: .url(URL(string: "javascript:alert(1)")!), as: .url) == nil)
        #expect(ShareOffer(loaded: .url(file), as: .url) == .file(file))
        #expect(ShareOffer(loaded: .url(page), as: .fileURL) == nil)
    }

    @Test func aPictureIsItsFileOrItsBytes() {
        let bytes = Data([1, 2, 3])
        let jpeg = ShareOffer.Kind.image(type: "public.jpeg")
        #expect(ShareOffer(loaded: .url(file), as: jpeg) == .file(file))
        #expect(ShareOffer(loaded: .data(bytes), as: jpeg) == .image(bytes, type: "public.jpeg"))
        #expect(ShareOffer(loaded: .picture(bytes), as: jpeg) == .image(bytes, type: "public.tiff"))
        #expect(ShareOffer(loaded: .data(Data()), as: jpeg) == nil)
        #expect(ShareOffer(loaded: .url(page), as: jpeg) == nil)
    }

    @Test func aPictureOfNoNamedTypeIsNamedByItsBytes() {
        let some = ShareOffer.Kind.image(type: "public.image")
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
        #expect(ShareOffer(loaded: .data(png), as: some) == .image(png, type: "public.png"))
        #expect(ShareOffer(loaded: .data(jpeg), as: some) == .image(jpeg, type: "public.jpeg"))
        #expect(ShareOffer(loaded: .data(Data([1, 2, 3])), as: some) == nil)
    }

    @Test func textIsAStringOrItsBytesAndNeverBlank() {
        let plain = ShareOffer.Kind.text(type: "public.plain-text")
        #expect(ShareOffer(loaded: .string("Hello"), as: plain) == .text("Hello"))
        #expect(ShareOffer(loaded: .data(Data("Hello".utf8)), as: plain) == .text("Hello"))
        #expect(ShareOffer(loaded: .string(" \n"), as: plain) == nil)
        #expect(ShareOffer(loaded: .data(Data([0xFF, 0xFE, 0xFD])), as: plain) == nil)
    }

    @Test func aShareForwardsOneKindAsADropDoes() {
        let other = URL(fileURLWithPath: "/Users/someone/Desktop/Other.pdf")
        let picture = ShareOffer.image(Data([1]), type: "public.png")
        #expect(
            ShareOffer.forwarded([.text("a"), .file(file), .link(page), .file(other), .file(file), picture])
                == .files([file, other]))
        #expect(
            ShareOffer.forwarded([.link(page), picture, .image(Data([2]), type: "public.png")])
                == .image(Data([1]), type: "public.png"))
        #expect(ShareOffer.forwarded([.text("a"), .link(page), .link(page)]) == .links([page]))
        #expect(ShareOffer.forwarded([.text("a"), .text("b")]) == .text("a\nb"))
    }

    @Test func aShareWithNothingFallsBackToWhatTheAppSaidThenToNothing() {
        #expect(ShareOffer.forwarded([], itemText: "Selected words") == .text("Selected words"))
        #expect(ShareOffer.forwarded([.text("own")], itemText: "said") == .text("own"))
        #expect(ShareOffer.forwarded([], itemText: "  ") == nil)
        #expect(ShareOffer.forwarded([]) == nil)
    }
}
