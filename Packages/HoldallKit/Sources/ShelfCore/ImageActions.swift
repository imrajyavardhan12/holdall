import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Target image formats for the Convert Image action.
public enum ImageFormat: String, CaseIterable, Hashable, Sendable {
    case png
    case jpeg
    case heic

    public var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        }
    }

    public var utType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .heic: "heic"
        }
    }

    /// Matching filename extensions for detecting files already in this format.
    public var matchingExtensions: Set<String> {
        switch self {
        case .png: ["png"]
        case .jpeg: ["jpg", "jpeg"]
        case .heic: ["heic", "heif"]
        }
    }

    var compressionQuality: CGFloat? {
        switch self {
        case .png: nil
        case .jpeg: 0.88
        case .heic: 0.85
        }
    }
}

/// On-device image transforms and text recognition using Apple frameworks (`Vision`, `ImageIO`, `PDFKit`).
/// Every transform writes a new file and never modifies the user's originals. Blocking: run off the main thread.
public enum ImageActions {
    public enum Failure: Error, Equatable {
        case unreadableImage
        case encodingFailed
        case nothingToConvert
    }

    public struct ExtractedText: Equatable, Sendable {
        public let text: String
        public let processed: Int
        public let failed: Int
    }

    /// Recognizes text in each image using Apple's on-device Vision framework, joining multiple images with a blank
    /// line. Checks `cancellation` between images.
    public static func extractText(from urls: [URL], cancellation: Cancellation = .never) -> ExtractedText {
        var parts: [String] = []
        var processed = 0
        var failed = 0
        for url in urls where !cancellation.isCancelled {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(url: url, options: [:])
            do {
                try handler.perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !joined.isEmpty { parts.append(joined) }
                processed += 1
            } catch {
                failed += 1
            }
        }
        return ExtractedText(text: parts.joined(separator: "\n\n"), processed: processed, failed: failed)
    }

    /// Writes a clean copy of `url` into `directory` with all EXIF, GPS, TIFF, and IPTC metadata removed.
    /// EXIF orientation is baked into the pixels so the clean copy displays upright everywhere with zero metadata.
    public static func stripMetadata(from url: URL, into directory: URL) throws -> URL {
        let (oriented, sourceType) = try loadOrientedImage(at: url)
        let destinationType = writableType(for: sourceType)
        let ext = destinationType.preferredFilenameExtension ?? "png"
        let base = cleanBaseName(of: url)
        let output = directory.appendingPathComponent("\(base) (Clean).\(ext)")
        let quality: CGFloat? = destinationType == .jpeg ? 0.92 : (destinationType == .heic ? 0.9 : nil)
        try write(oriented, to: output, type: destinationType, quality: quality)
        return output
    }

    /// Converts `url` to `format`, writing the new file into `directory`.
    public static func convert(_ url: URL, to format: ImageFormat, into directory: URL) throws -> URL {
        let (oriented, _) = try loadOrientedImage(at: url)
        let base = cleanBaseName(of: url)
        let output = directory.appendingPathComponent("\(base).\(format.fileExtension)")
        try write(oriented, to: output, type: format.utType, quality: format.compressionQuality)
        return output
    }

    /// Combines one or more images into a single PDF written at `destination`, one page per image, sized to each
    /// image's oriented pixel dimensions.
    public static func makePDF(from urls: [URL], to destination: URL, cancellation: Cancellation = .never) throws {
        guard !urls.isEmpty else { throw Failure.nothingToConvert }
        let document = PDFDocument()
        for url in urls {
            try cancellation.checkCancellation()
            let (oriented, _) = try loadOrientedImage(at: url)
            let size = NSSize(width: oriented.width, height: oriented.height)
            let image = NSImage(cgImage: oriented, size: size)
            guard let page = PDFPage(image: image) else { throw Failure.encodingFailed }
            document.insert(page, at: document.pageCount)
        }
        try cancellation.checkCancellation()
        guard document.pageCount > 0, document.write(to: destination) else {
            throw Failure.encodingFailed
        }
    }

    /// Suggested filename for a PDF created from `urls`.
    public static func pdfName(for urls: [URL]) -> String {
        guard urls.count == 1, let first = urls.first else { return "Images.pdf" }
        return "\(cleanBaseName(of: first)).pdf"
    }

    // MARK: Internals

    private static func cleanBaseName(of url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        return base.isEmpty ? "Image" : base
    }

    private static func writableType(for sourceType: UTType?) -> UTType {
        guard let sourceType else { return .png }
        for supported in [UTType.png, .jpeg, .heic, .tiff] where sourceType.conforms(to: supported) {
            return supported
        }
        return .png
    }

    private static func loadOrientedImage(at url: URL) throws -> (image: CGImage, sourceType: UTType?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            CGImageSourceGetCount(source) > 0
        else { throw Failure.unreadableImage }
        let primaryIndex = CGImageSourceGetPrimaryImageIndex(source)
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, primaryIndex, nil) else {
            throw Failure.unreadableImage
        }
        let type = (CGImageSourceGetType(source) as String?).flatMap(UTType.init)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, primaryIndex, nil) as? [CFString: Any]
        let rawOrientation = properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let oriented = bakeOrientation(cgImage, rawOrientation: rawOrientation) ?? cgImage
        return (oriented, type)
    }

    /// Applies an EXIF orientation (`1...8`) to `image` pixels so no orientation metadata is needed.
    /// Falls back to standard sRGB when the source color space (CMYK, Indexed, Lab, extended RGB) isn't accepted by an
    /// 8-bit RGBA bitmap context.
    private static func bakeOrientation(_ image: CGImage, rawOrientation: UInt32) -> CGImage? {
        guard rawOrientation != 1, (2...8).contains(rawOrientation) else { return image }
        let width = image.width
        let height = image.height
        let swapsAxes = [5, 6, 7, 8].contains(rawOrientation)
        let targetWidth = swapsAxes ? height : width
        let targetHeight = swapsAxes ? width : height
        guard let context = makeRGBAContext(width: targetWidth, height: targetHeight, preferredSpace: image.colorSpace)
        else { return nil }

        let w = CGFloat(width)
        let h = CGFloat(height)
        switch rawOrientation {
        case 2:
            context.translateBy(x: w, y: 0)
            context.scaleBy(x: -1, y: 1)
        case 3:
            context.translateBy(x: w, y: h)
            context.rotate(by: .pi)
        case 4:
            context.translateBy(x: 0, y: h)
            context.scaleBy(x: 1, y: -1)
        case 5:
            context.translateBy(x: h, y: w)
            context.scaleBy(x: -1, y: 1)
            context.rotate(by: -.pi / 2)
        case 6:
            context.translateBy(x: 0, y: w)
            context.rotate(by: -.pi / 2)
        case 7:
            context.scaleBy(x: -1, y: 1)
            context.rotate(by: .pi / 2)
        case 8:
            context.translateBy(x: h, y: 0)
            context.rotate(by: .pi / 2)
        default:
            break
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }

    private static func makeRGBAContext(
        width: Int, height: Int, preferredSpace: CGColorSpace?,
        alphaInfo: CGImageAlphaInfo = .premultipliedLast
    ) -> CGContext? {
        if let preferredSpace, preferredSpace.model == .rgb, preferredSpace.supportsOutput,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: preferredSpace, bitmapInfo: alphaInfo.rawValue)
        {
            return context
        }
        let fallback = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: fallback, bitmapInfo: alphaInfo.rawValue)
    }

    /// Composites an image with an alpha channel over opaque white before encoding to alpha-less formats like JPEG.
    private static func flattenedOverWhiteIfNeeded(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return image
        default:
            break
        }
        guard
            let context = makeRGBAContext(
                width: image.width, height: image.height, preferredSpace: image.colorSpace, alphaInfo: .noneSkipLast)
        else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    private static func write(_ image: CGImage, to url: URL, type: UTType, quality: CGFloat?) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw Failure.encodingFailed }
        let prepared = type.conforms(to: .jpeg) ? flattenedOverWhiteIfNeeded(image) : image
        var options: [CFString: Any] = [:]
        if let quality {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(destination, prepared, options.isEmpty ? nil : options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw Failure.encodingFailed
        }
    }
}
