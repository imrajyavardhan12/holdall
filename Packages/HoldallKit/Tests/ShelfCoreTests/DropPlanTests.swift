import Foundation
import Testing
import UniformTypeIdentifiers

@testable import ShelfCore

@Suite("DropPlan")
struct DropPlanTests {
    private let pageURL = URL(string: "https://www.example.com/title/123/")!

    /// Recorded from a Safari image drag (macOS 27): one JPEG promise, inline JPEG and TIFF, the page URL.
    private var safariImageDrag: PasteboardSnapshot {
        PasteboardSnapshot(
            promiseContentTypes: [[.jpeg]],
            inlineImageTypes: [.jpeg, .tiff],
            webLinks: [pageURL],
            text: pageURL.absoluteString,
            suggestedFileName: "poster@._V1_.jpg"
        )
    }

    @Test func safariImageUsesInlineBytesMatchingThePromise() {
        #expect(DropPlan.choose(for: safariImageDrag) == .inlineImage(.jpeg))
    }

    @Test func promiseWinsWhenInlineDataIsADifferentFormat() {
        // Photos-style: promises the HEIC original but only offers an inline TIFF preview.
        let snapshot = PasteboardSnapshot(promiseContentTypes: [[.heic]], inlineImageTypes: [.tiff])
        #expect(DropPlan.choose(for: snapshot) == .promises(count: 1, fallbackImageType: .tiff))
    }

    @Test func promiseWithoutInlineDataHasNoFallback() {
        // Chromium-style: a promise and the page URL, no image bytes.
        let snapshot = PasteboardSnapshot(promiseContentTypes: [[.jpeg]], webLinks: [pageURL])
        #expect(DropPlan.choose(for: snapshot) == .promises(count: 1, fallbackImageType: nil))
    }

    @Test func genericDataPromiseIsNeverReplacedByAnInlineImage() {
        // A Mail message promise must not be satisfied by an unrelated inline preview.
        let snapshot = PasteboardSnapshot(promiseContentTypes: [[.data]], inlineImageTypes: [.png])
        #expect(DropPlan.choose(for: snapshot) == .promises(count: 1, fallbackImageType: .png))
    }

    @Test func multiplePromisesGetNoFallback() {
        let snapshot = PasteboardSnapshot(promiseContentTypes: [[.jpeg], [.jpeg]], inlineImageTypes: [.jpeg])
        #expect(DropPlan.choose(for: snapshot) == .promises(count: 2, fallbackImageType: nil))
    }

    @Test func filesWinOverEverything() {
        let file = URL(fileURLWithPath: "/tmp/a.txt")
        var snapshot = safariImageDrag
        snapshot.fileURLs = [file]
        #expect(DropPlan.choose(for: snapshot) == .files([file]))
    }

    @Test func compressedFormatsArePreferredOverTIFF() {
        let snapshot = PasteboardSnapshot(inlineImageTypes: [.tiff, .png])
        #expect(DropPlan.choose(for: snapshot) == .inlineImage(.png))
    }

    @Test func inlineImageWinsOverItsPageURL() {
        let snapshot = PasteboardSnapshot(inlineImageTypes: [.gif], webLinks: [pageURL])
        #expect(DropPlan.choose(for: snapshot) == .inlineImage(.gif))
    }

    @Test func linksThenTextAreTheFallbacks() {
        #expect(DropPlan.choose(for: PasteboardSnapshot(webLinks: [pageURL], text: "x")) == .webLinks([pageURL]))
        #expect(DropPlan.choose(for: PasteboardSnapshot(text: "hello")) == .text("hello"))
        #expect(DropPlan.choose(for: PasteboardSnapshot(text: "  \n")) == nil)
        #expect(DropPlan.choose(for: PasteboardSnapshot()) == nil)
    }
}

@Suite("Image file names")
struct ImageFileNameTests {
    @Test(arguments: [
        ("poster@._V1_.jpg", UTType.jpeg, "poster@._V1_.jpg"),
        ("photo.jpeg", UTType.jpeg, "photo.jpeg"),
        ("photo", UTType.png, "photo.png"),
        ("photo.webp", UTType.jpeg, "photo.webp.jpeg"),
        ("Reacher.S01", UTType.png, "Reacher.S01.png"),
        ("a/b:c.png", UTType.png, "a-b-c.png"),
    ])
    func suggestedNamesKeepAMatchingExtension(suggested: String, type: UTType, expected: String) {
        #expect(ItemStorage.imageFileName(suggestedName: suggested, type: type) == expected)
    }

    @Test func missingSuggestionFallsBackToGenericName() {
        #expect(ItemStorage.imageFileName(suggestedName: nil, type: .png) == "Image.png")
        #expect(ItemStorage.imageFileName(suggestedName: "", type: .gif) == "Image.gif")
    }
}
