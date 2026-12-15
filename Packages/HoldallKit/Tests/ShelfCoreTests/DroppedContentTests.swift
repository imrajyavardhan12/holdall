import AppKit
import Testing
import UniformTypeIdentifiers

@testable import ShelfCore

// One at a time: all at once, beside the text recognition test, they sometimes hung the whole run.
@Suite("DroppedContent", .serialized)
struct DroppedContentTests {
    /// A private pasteboard, so tests never touch the user's clipboard.
    private func makePasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("HoldallTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    @Test func emptyPasteboardDecodesToNothing() {
        #expect(DroppedContent.read(from: makePasteboard()) == nil)
    }

    @Test func fileURLsWinOverOtherRepresentations() throws {
        let scratch = try TemporaryDirectory()
        let file = try scratch.makeFile(named: "report.pdf")
        let pasteboard = makePasteboard()
        pasteboard.writeObjects([file as NSURL])
        pasteboard.setString("report", forType: .string)

        guard case .files(let urls) = DroppedContent.read(from: pasteboard) else {
            Issue.record("Expected files")
            return
        }
        #expect(urls.map(\.lastPathComponent) == ["report.pdf"])
    }

    @Test func imageDataWinsOverItsWebAddress() throws {
        let pasteboard = makePasteboard()
        let link = try #require(URL(string: "https://example.com/cat.png"))
        pasteboard.writeObjects([link as NSURL])
        pasteboard.setData(Data([1, 2, 3]), forType: .png)

        guard case .image(let image) = DroppedContent.read(from: pasteboard) else {
            Issue.record("Expected image")
            return
        }
        #expect(image.data == Data([1, 2, 3]))
        #expect(image.type == .png)
    }

    @Test func jpegIsReadInsteadOfTheLargerTIFFCopy() {
        let pasteboard = makePasteboard()
        pasteboard.setData(Data([9, 9, 9, 9]), forType: .tiff)
        pasteboard.setData(Data([1, 2]), forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier))
        pasteboard.setString("photo.jpg", forType: DroppedContent.suggestedFileNameType)

        guard case .image(let image) = DroppedContent.read(from: pasteboard) else {
            Issue.record("Expected image")
            return
        }
        #expect(image.type == .jpeg)
        #expect(image.data == Data([1, 2]))
        #expect(image.suggestedName == "photo.jpg")
    }

    @Test func webLinksAreKeptAndOtherSchemesDropped() throws {
        let pasteboard = makePasteboard()
        let links = try ["https://example.com", "mailto:someone@example.com"].map { try #require(URL(string: $0)) }
        pasteboard.writeObjects(links.map { $0 as NSURL })

        guard case .webLinks(let urls) = DroppedContent.read(from: pasteboard) else {
            Issue.record("Expected web links")
            return
        }
        #expect(urls.map(\.absoluteString) == ["https://example.com"])
    }

    @Test func plainTextIsTheLastResort() {
        let pasteboard = makePasteboard()
        pasteboard.setString("hello", forType: .string)
        guard case .text(let text) = DroppedContent.read(from: pasteboard) else {
            Issue.record("Expected text")
            return
        }
        #expect(text == "hello")
    }

    // The promise is written lazily by this process, and AppKit fulfils it on the main thread only.
    @Test @MainActor func promisesAreReadUnlessLeftOut() throws {
        let source = PromiseSource()
        let pasteboard = makePasteboard()
        pasteboard.writeObjects([NSFilePromiseProvider(fileType: UTType.jpeg.identifier, delegate: source)])
        pasteboard.setString("caption", forType: .string)

        guard case .promises(let receivers, _) = DroppedContent.read(from: pasteboard) else {
            Issue.record("Expected promises")
            return
        }
        #expect(receivers.count == 1)
        // A service's pasteboard: the promise would never be answered, so the text is read instead.
        guard case .text(let text) = DroppedContent.read(from: pasteboard, includingPromises: false) else {
            Issue.record("Expected text")
            return
        }
        #expect(text == "caption")
    }

    @Test func whitespaceOnlyTextIsIgnored() {
        let pasteboard = makePasteboard()
        pasteboard.setString("  \n ", forType: .string)
        #expect(DroppedContent.read(from: pasteboard) == nil)
    }
}

/// Promises a file it never writes: only what the pasteboard says about it is read.
private final class PromiseSource: NSObject, NSFilePromiseProviderDelegate {
    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        "photo.jpg"
    }

    func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void
    ) {
        completionHandler(CocoaError(.featureUnsupported))
    }
}
