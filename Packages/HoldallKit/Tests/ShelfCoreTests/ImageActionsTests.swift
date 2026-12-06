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

    @Test func stripMetadataPreservesOrientationForCMYKImages() throws {
        let dir = try TemporaryDirectory()
        // Build a 120×60 CMYK bitmap and save it with EXIF orientation 6 (90° CW → should become 60×120).
        let cmykSpace = CGColorSpaceCreateDeviceCMYK()
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: false, isPlanar: false, colorSpaceName: .deviceCMYK, bytesPerRow: 0, bitsPerPixel: 0)!
        // Fill with solid cyan in CMYK so it's valid non-empty image data.
        if let bytes = rep.bitmapData {
            for offset in stride(from: 0, to: 120 * 60 * 4, by: 4) {
                bytes[offset] = 200
                bytes[offset + 1] = 0
                bytes[offset + 2] = 0
                bytes[offset + 3] = 0
            }
        }
        let cgCMYK = CGImage(
            width: 120, height: 60, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rep.bytesPerRow,
            space: cmykSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: CGDataProvider(data: Data(bytes: rep.bitmapData!, count: 120 * 60 * 4) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let source = dir.url.appendingPathComponent("cmyk.jpg")
        let dest = CGImageDestinationCreateWithURL(source as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cgCMYK, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let outDir = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let cleaned = try ImageActions.stripMetadata(from: source, into: outDir)
        let readBack = CGImageSourceCreateWithURL(cleaned as CFURL, nil)!
        let rotated = CGImageSourceCreateImageAtIndex(readBack, 0, nil)!
        #expect(rotated.width == 60)
        #expect(rotated.height == 120)
    }

    @Test func convertingTransparentPNGToJPEGFlattensOverWhite() throws {
        let dir = try TemporaryDirectory()
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        // Fully transparent pixels (all zeros).
        memset(rep.bitmapData!, 0, 32 * 32 * 4)
        let source = dir.url.appendingPathComponent("clear.png")
        let dest = CGImageDestinationCreateWithURL(source as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, rep.cgImage!, nil)
        #expect(CGImageDestinationFinalize(dest))

        let outDir = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let jpeg = try ImageActions.convert(source, to: .jpeg, into: outDir)
        let readBack = CGImageSourceCreateWithURL(jpeg as CFURL, nil)!
        let cg = CGImageSourceCreateImageAtIndex(readBack, 0, nil)!
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        // White background, not black.
        #expect(pixel[0] > 245 && pixel[1] > 245 && pixel[2] > 245)
    }

    @Test func resizeScalesProportionallyAndNeverUpscalesForMaxEdgePresets() throws {
        let dir = try TemporaryDirectory()
        let outDir = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // 2400×1200 landscape image -> 50% gives 1200×600; max1920 gives 1920×960; max1280 gives 1280×640.
        let wide = try makeTestImage(width: 2400, height: 1200, type: .png, in: dir.url, name: "wide.png")
        let half = try ImageActions.resize(wide, preset: .half, into: outDir)
        let hd = try ImageActions.resize(wide, preset: .max1920, into: outDir)
        let web = try ImageActions.resize(wide, preset: .max1280, into: outDir)

        #expect(half.lastPathComponent == "wide (50%).png")
        #expect(hd.lastPathComponent == "wide (1920px).png")
        #expect(web.lastPathComponent == "wide (1280px).png")

        func dimensions(_ url: URL) -> (Int, Int) {
            let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
            let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)!
            return (cg.width, cg.height)
        }
        #expect(dimensions(half) == (1200, 600))
        #expect(dimensions(hd) == (1920, 960))
        #expect(dimensions(web) == (1280, 640))

        // Small 400×200 image is never upscaled by max1920 / max1280.
        let small = try makeTestImage(width: 400, height: 200, type: .png, in: dir.url, name: "small.png")
        let kept = try ImageActions.resize(small, preset: .max1920, into: outDir)
        #expect(dimensions(kept) == (400, 200))
    }

    @Test func compressWritesValidWebJPEGWithoutModifyingOriginal() throws {
        let dir = try TemporaryDirectory()
        let outDir = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let source = try makeTestImage(width: 600, height: 400, type: .png, in: dir.url, name: "shot.png")
        let compressed = try ImageActions.compress(source, into: outDir)
        #expect(compressed.lastPathComponent == "shot (Compressed).jpg")
        #expect(FileManager.default.fileExists(atPath: source.path))
        let src = CGImageSourceCreateWithURL(compressed as CFURL, nil)!
        let type = (CGImageSourceGetType(src) as String?).flatMap(UTType.init)
        #expect(type?.conforms(to: .jpeg) == true)
        let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        #expect(cg.width == 600 && cg.height == 400)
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

    @Test func refusesPasswordProtectedPDFsInsteadOfWritingBlankPages() throws {
        let dir = try TemporaryDirectory()
        let plain = dir.url.appendingPathComponent("plain.pdf")
        let locked = dir.url.appendingPathComponent("locked.pdf")
        try makePDF(pages: 1, at: plain)
        let doc = PDFDocument()
        let image = NSImage(size: NSSize(width: 80, height: 80), flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }
        doc.insert(PDFPage(image: image)!, at: 0)
        #expect(
            doc.write(
                to: locked,
                withOptions: [
                    PDFDocumentWriteOption.userPasswordOption: "secret",
                    PDFDocumentWriteOption.ownerPasswordOption: "owner",
                ]))

        let out = dir.url.appendingPathComponent("Merged.pdf")
        #expect(throws: PDFActions.Failure.lockedPDF) {
            try PDFActions.merge([plain, locked], to: out)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func protectsPDFWithPasswordAndRefusesEmptyOrAlreadyLocked() throws {
        let dir = try TemporaryDirectory()
        let plain = dir.url.appendingPathComponent("Contract.pdf")
        try makePDF(pages: 2, at: plain)
        let outDir = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        #expect(throws: PDFActions.Failure.emptyPassword) {
            try PDFActions.protect(plain, password: "", into: outDir)
        }
        #expect(!PDFActions.isSupportedPassword("café123"))
        #expect(throws: PDFActions.Failure.unsupportedPassword) {
            try PDFActions.protect(plain, password: "café123", into: outDir)
        }

        let protected = try PDFActions.protect(plain, password: "holdall-test-pass", into: outDir)
        #expect(protected.lastPathComponent == "Contract (Protected).pdf")
        let lockedDoc = try #require(PDFDocument(url: protected))
        #expect(lockedDoc.isLocked)
        #expect(!lockedDoc.unlock(withPassword: "wrong"))
        #expect(lockedDoc.unlock(withPassword: "holdall-test-pass"))
        #expect(lockedDoc.pageCount == 2)

        #expect(throws: PDFActions.Failure.lockedPDF) {
            try PDFActions.protect(protected, password: "another", into: outDir)
        }
    }
}
