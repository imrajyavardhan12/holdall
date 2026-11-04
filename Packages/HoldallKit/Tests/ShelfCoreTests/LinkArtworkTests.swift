import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import ShelfCore

@Suite("LinkArtwork")
struct LinkArtworkTests {
    @Test(arguments: [
        PixelSize(width: 1200, height: 630),  // The usual Open Graph card.
        PixelSize(width: 960, height: 1200),
        PixelSize(width: 200, height: 200),
        PixelSize(width: 800, height: 200),  // 4:1 is still a picture.
    ])
    func sharpPreviewsAreUsed(size: PixelSize) {
        #expect(LinkArtwork.isUsablePreview(size))
    }

    @Test(arguments: [
        PixelSize(width: 160, height: 160),  // A site logo standing in for a preview: soft when enlarged.
        PixelSize(width: 1200, height: 199),
        PixelSize(width: 1600, height: 300),  // A banner: a sliver in a square tile.
        PixelSize(width: 300, height: 1600),
        PixelSize(width: 0, height: 0),
    ])
    func smallOrBannerPreviewsAreNot(size: PixelSize) {
        #expect(!LinkArtwork.isUsablePreview(size))
    }

    @Test func siteIconsNeedEnoughPixelsForABadge() {
        #expect(LinkArtwork.isUsableSiteIcon(PixelSize(width: 180, height: 180)))
        #expect(LinkArtwork.isUsableSiteIcon(PixelSize(width: 32, height: 32)))
        #expect(!LinkArtwork.isUsableSiteIcon(PixelSize(width: 16, height: 16)))
        #expect(!LinkArtwork.isUsableSiteIcon(PixelSize(width: 180, height: 20)))
    }

    /// The size `decode` measured, without decoding: everything is refused.
    private func measured(_ data: Data) -> PixelSize? {
        guard case .refused(let size) = LinkArtwork.decode(data, maximumSide: 1024, accepting: { _ in false })
        else { return nil }
        return size
    }

    @Test func largestImageInDataIsMeasured() throws {
        let png = try ImageFixture.data(type: .png, sizes: [(1200, 630)])
        #expect(measured(png) == PixelSize(width: 1200, height: 630))

        // Icon files carry several sizes; the best one counts.
        let tiff = try ImageFixture.data(type: .tiff, sizes: [(16, 16), (64, 64), (32, 32)])
        #expect(measured(tiff) == PixelSize(width: 64, height: 64))

        #expect(measured(Data("<html></html>".utf8)) == nil)
        #expect(measured(Data()) == nil)
    }

    @Test func imagesTooLargeToDecodeSafelyAreRefused() {
        // A small file can claim huge dimensions; decoding it would take gigabytes.
        #expect(!LinkArtwork.isUsablePreview(PixelSize(width: 30000, height: 30000)))
        #expect(!LinkArtwork.isUsableSiteIcon(PixelSize(width: 20000, height: 20000)))
        #expect(LinkArtwork.isUsablePreview(PixelSize(width: 4000, height: 3000)))
    }

    @Test func picturesAreDecodedAtReducedSize() throws {
        let any: (PixelSize) -> Bool = { _ in true }
        let wide = try ImageFixture.data(type: .png, sizes: [(3000, 1000)])
        guard case .image(let reduced, let size) = LinkArtwork.decode(wide, maximumSide: 1024, accepting: any) else {
            Issue.record("not decoded")
            return
        }
        #expect(max(reduced.width, reduced.height) == 1024)
        #expect(size == PixelSize(width: 3000, height: 1000))
        // Small pictures are not enlarged.
        let small = try ImageFixture.data(type: .png, sizes: [(100, 50)])
        guard case .image(let kept, _) = LinkArtwork.decode(small, maximumSide: 1024, accepting: any) else {
            Issue.record("not decoded")
            return
        }
        #expect(kept.width == 100 && kept.height == 50)
        // Several sizes in one file (like a site icon): the largest is checked and decoded.
        let icon = try ImageFixture.data(type: .tiff, sizes: [(16, 16), (180, 180), (32, 32)])
        guard case .image(let largest, _) = LinkArtwork.decode(icon, maximumSide: 512, accepting: any) else {
            Issue.record("not decoded")
            return
        }
        #expect(largest.width == 180)
    }

    @Test func refusedPicturesAreNotDecoded() throws {
        let logo = try ImageFixture.data(type: .png, sizes: [(160, 160)])
        guard
            case .refused(let size) = LinkArtwork.decode(
                logo, maximumSide: 1024, accepting: LinkArtwork.isUsablePreview)
        else {
            Issue.record("not refused")
            return
        }
        #expect(size == PixelSize(width: 160, height: 160))
        guard case .unreadable = LinkArtwork.decode(Data("text".utf8), maximumSide: 1024, accepting: { _ in true })
        else {
            Issue.record("read")
            return
        }
    }

    @Test func absurdClaimedSidesAreRefusedWithoutOverflow() {
        // Larger than Int.max / 4: multiplying it for the aspect check would trap.
        let absurd = PixelSize(width: Int.max / 2, height: Int.max / 3)
        #expect(!LinkArtwork.isUsablePreview(absurd))
        #expect(!LinkArtwork.isUsableSiteIcon(absurd))
    }

    @Test func hugeClaimedSizesAreOrderedWithoutOverflow() {
        // A crafted header can claim any size; multiplying two such values overflows Int.
        // Frames are compared by `pixelCount` (`largestFrame`), which stays exact enough to order them.
        let huge = PixelSize(width: Int(UInt32.max), height: Int(UInt32.max))
        #expect(huge.pixelCount > PixelSize(width: 10, height: 10).pixelCount)
        #expect(huge.pixelCount > PixelSize(width: Int(UInt32.max), height: Int(UInt32.max) - 1).pixelCount)
    }

    @Test func imageFilesAreMeasuredAsDisplayed() throws {
        let directory = try TemporaryDirectory()
        let upright = directory.url.appendingPathComponent("upright.png")
        try ImageFixture.data(type: .png, sizes: [(100, 50)]).write(to: upright)
        #expect(PixelSize.ofImage(at: upright) == PixelSize(width: 100, height: 50))

        // A camera photo stored sideways with an EXIF rotation shows (and counts) as portrait.
        let rotated = directory.url.appendingPathComponent("rotated.jpg")
        try ImageFixture.data(type: .jpeg, sizes: [(100, 50)], orientation: 6).write(to: rotated)
        #expect(PixelSize.ofImage(at: rotated) == PixelSize(width: 50, height: 100))

        #expect(PixelSize.ofImage(at: try directory.makeFile(named: "notes.txt")) == nil)
    }

    @Test func customIconKindIsRecordedOnTheFile() throws {
        let directory = try TemporaryDirectory()
        let file = try directory.makeFile(named: "Example.webloc")
        #expect(CustomIconKind.recorded(on: file) == nil)

        try CustomIconKind.icon.record(on: file)
        #expect(CustomIconKind.recorded(on: file) == .icon)

        try CustomIconKind.preview.record(on: file)
        #expect(CustomIconKind.recorded(on: file) == .preview)

        // The record travels with the file when it is renamed.
        let renamed = directory.url.appendingPathComponent("Renamed.webloc")
        try FileManager.default.moveItem(at: file, to: renamed)
        #expect(CustomIconKind.recorded(on: renamed) == .preview)
    }
}

/// Builds real image bytes for tests.
enum ImageFixture {
    static func data(type: UTType, sizes: [(Int, Int)], orientation: Int? = nil) throws -> Data {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData, type.identifier as CFString, sizes.count, nil)
        else { throw FixtureError.unsupported }
        for (width, height) in sizes {
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
            context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
            guard let image = context?.makeImage() else { throw FixtureError.unsupported }
            let properties = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
            CGImageDestinationAddImage(destination, image, properties)
        }
        guard CGImageDestinationFinalize(destination) else { throw FixtureError.unsupported }
        return data as Data
    }

    enum FixtureError: Error { case unsupported }
}

@Suite("ImageTrimming")
struct ImageTrimmingTests {
    /// A transparent canvas with one opaque rectangle (top-left origin).
    private func canvas(width: Int, height: Int, opaque: CGRect?) throws -> CGImage {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if let opaque {
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            // CoreGraphics draws bottom-up; flip so the rectangle is given top-down, like the result.
            context.fill(
                CGRect(x: opaque.minX, y: CGFloat(height) - opaque.maxY, width: opaque.width, height: opaque.height))
        }
        return try #require(context.makeImage())
    }

    @Test func paddingAroundAPictureIsFound() throws {
        // A portrait picture fitted into a square icon: transparent bars left and right.
        let image = try canvas(width: 100, height: 100, opaque: CGRect(x: 10, y: 0, width: 80, height: 100))
        #expect(ImageTrimming.visibleBounds(of: image) == CGRect(x: 10, y: 0, width: 80, height: 100))

        let banner = try canvas(width: 100, height: 100, opaque: CGRect(x: 0, y: 25, width: 100, height: 50))
        let trimmed = ImageTrimming.trimmed(banner)
        #expect(trimmed.width == 100 && trimmed.height == 50)
    }

    @Test func aTrimmedImageDoesNotKeepItsMarginInMemory() throws {
        // A plain crop keeps the whole original bitmap alive, which shows in its rows being as long as the original's:
        // measured, 60 banners cut from 512-pixel squares held 61 MB, for 15 MB of visible pixels.
        let original = try canvas(width: 512, height: 512, opaque: CGRect(x: 192, y: 192, width: 128, height: 128))
        let trimmed = ImageTrimming.trimmed(original)
        #expect(trimmed.width == 128)
        #expect(trimmed.height == 128)
        #expect(trimmed.bytesPerRow < original.bytesPerRow / 2)
        #expect(ImageTrimming.visibleBounds(of: trimmed) == CGRect(x: 0, y: 0, width: 128, height: 128))
    }

    @Test func trimmingKeepsThePictureTheRightWayUp() throws {
        let context = try #require(
            CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Red above blue, in the middle of a transparent square. CoreGraphics draws bottom-up.
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 24, y: 24, width: 16, height: 8))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 24, y: 32, width: 16, height: 8))
        let trimmed = ImageTrimming.trimmed(try #require(context.makeImage()))
        #expect(trimmed.width == 16 && trimmed.height == 16)

        var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(trimmed, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        // The bitmap's first row is the top of the image.
        #expect(Array(pixels[0..<3]) == [255, 0, 0])
        #expect(Array(pixels[(15 * 16 * 4)..<(15 * 16 * 4 + 3)]) == [0, 0, 255])
    }

    @Test func unpaddedAndEmptyImagesAreLeftAlone() throws {
        let full = try canvas(width: 40, height: 30, opaque: CGRect(x: 0, y: 0, width: 40, height: 30))
        #expect(ImageTrimming.visibleBounds(of: full) == CGRect(x: 0, y: 0, width: 40, height: 30))

        let empty = try canvas(width: 40, height: 30, opaque: nil)
        #expect(ImageTrimming.visibleBounds(of: empty) == nil)
        #expect(ImageTrimming.trimmed(empty).width == 40)
    }
}
