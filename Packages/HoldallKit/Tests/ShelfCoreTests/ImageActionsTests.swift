import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers

@testable import ShelfCore

@Suite("ImageActions")
struct ImageActionsTests {
    private func makeTestImage(
        width: Int = 240, height: Int = 80, text: String? = nil, metadata: [CFString: Any]? = nil,
        type: UTType = .jpeg, in directory: URL, name: String = "photo.jpg"
    ) throws -> URL {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        if let text {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 36),
                .foregroundColor: NSColor.black,
            ]
            (text as NSString).draw(at: NSPoint(x: 16, y: 18), withAttributes: attrs)
        }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        let url = directory.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, rep.cgImage!, metadata as CFDictionary?)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test func stripMetadataRemovesExifAndGpsWhilePreservingOrientation() throws {
        let dir = try TemporaryDirectory()
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,  // 90° clockwise: 240×80 becomes 80×240.
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Secret camera note"],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 37.3349, kCGImagePropertyGPSLongitude: 122.009,
            ],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFSoftware: "TestCamera 1.0"],
        ]
        let source = try makeTestImage(metadata: properties, in: dir.url, name: "trip.jpg")
        let outDir = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let cleaned = try ImageActions.stripMetadata(from: source, into: outDir)
        #expect(cleaned.lastPathComponent == "trip (Clean).jpeg")

        let readBack = CGImageSourceCreateWithURL(cleaned as CFURL, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(readBack, 0, nil) as? [CFString: Any]
        #expect(props?[kCGImagePropertyGPSDictionary] == nil)
        let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)
        let tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFSoftware] == nil)
        // Orientation 6 swapped 240×80 pixels into an upright 80×240 bitmap.
        let image = CGImageSourceCreateImageAtIndex(readBack, 0, nil)!
        #expect(image.width == 80)
        #expect(image.height == 240)
    }

    @Test func convertChangesFormatWithoutTouchingTheOriginal() throws {
        let dir = try TemporaryDirectory()
        let source = try makeTestImage(type: .png, in: dir.url, name: "diagram.png")
        let outDir = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let converted = try ImageActions.convert(source, to: .jpeg, into: outDir)
        #expect(converted.lastPathComponent == "diagram.jpg")
        #expect(FileManager.default.fileExists(atPath: source.path))
        let imageSource = CGImageSourceCreateWithURL(converted as CFURL, nil)!
        let type = (CGImageSourceGetType(imageSource) as String?).flatMap(UTType.init)
        #expect(type?.conforms(to: .jpeg) == true)
    }

    @Test func makePDFCombinesImagesInOrder() throws {
        let dir = try TemporaryDirectory()
        let first = try makeTestImage(width: 200, height: 100, type: .png, in: dir.url, name: "one.png")
        let second = try makeTestImage(width: 120, height: 180, type: .png, in: dir.url, name: "two.png")
        let pdfURL = dir.url.appendingPathComponent("Images.pdf")

        try ImageActions.makePDF(from: [first, second], to: pdfURL)
        let doc = PDFDocument(url: pdfURL)
        #expect(doc?.pageCount == 2)
        #expect(ImageActions.pdfName(for: [first]) == "one.pdf")
        #expect(ImageActions.pdfName(for: [first, second]) == "Images.pdf")
    }

    @Test func extractTextRecognizesPrintedTextInImages() throws {
        let dir = try TemporaryDirectory()
        let source = try makeTestImage(
            width: 360, height: 90, text: "HOLDALL 2026", type: .png, in: dir.url, name: "note.png")
        let result = ImageActions.extractText(from: [source])
        #expect(result.processed == 1)
        #expect(result.failed == 0)
        #expect(result.text.localizedCaseInsensitiveContains("HOLDALL"))
    }
}

@Suite("PDFActions")
struct PDFActionsTests {
    private func makePDF(pages: Int, at url: URL) throws {
        let doc = PDFDocument()
        for index in 0..<pages {
            let image = NSImage(size: NSSize(width: 100 + index * 20, height: 100), flipped: false) { rect in
                NSColor.systemBlue.setFill()
                rect.fill()
                return true
            }
            doc.insert(PDFPage(image: image)!, at: doc.pageCount)
        }
        #expect(doc.write(to: url))
    }

    @Test func mergesMultiplePDFsInOrder() throws {
        let dir = try TemporaryDirectory()
        let first = dir.url.appendingPathComponent("a.pdf")
        let second = dir.url.appendingPathComponent("b.pdf")
        try makePDF(pages: 2, at: first)
        try makePDF(pages: 3, at: second)

        let out = dir.url.appendingPathComponent("Merged.pdf")
        let total = try PDFActions.merge([first, second], to: out)
        #expect(total == 5)
        #expect(PDFDocument(url: out)?.pageCount == 5)
    }

    @Test func refusesFewerThanTwoPDFs() throws {
        let dir = try TemporaryDirectory()
        let only = dir.url.appendingPathComponent("only.pdf")
        try makePDF(pages: 1, at: only)
        #expect(throws: PDFActions.Failure.nothingToMerge) {
            try PDFActions.merge([only], to: dir.url.appendingPathComponent("Merged.pdf"))
        }
    }
}
