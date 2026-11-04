import Foundation
import ImageIO

/// Width and height of an image in pixels.
public struct PixelSize: Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    var shortSide: Int { min(width, height) }
    /// As `Double`: sizes come from untrusted headers, and their product can overflow `Int`.
    var pixelCount: Double { Double(width) * Double(height) }
    var longSide: Int { max(width, height) }
}

extension PixelSize {
    /// The index and size of the largest image in `source` (icon files hold several sizes).
    static func largestFrame(in source: CGImageSource) -> (index: Int, size: PixelSize)? {
        let frames = (0..<CGImageSourceGetCount(source)).compactMap { index in
            size(of: source, at: index, applyingOrientation: false).map { (index: index, size: $0) }
        }
        return frames.max { $0.size.pixelCount < $1.size.pixelCount }
    }

    /// The size an image file is displayed at (EXIF rotation applied), read from its header.
    public static func ofImage(at url: URL) -> PixelSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
            CGImageSourceGetCount(source) > 0
        else { return nil }
        return size(of: source, at: CGImageSourceGetPrimaryImageIndex(source), applyingOrientation: true)
    }

    static func size(of source: CGImageSource, at index: Int, applyingOrientation: Bool) -> PixelSize? {
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        // Orientations 5–8 turn the stored image a quarter turn.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return applyingOrientation && (5...8).contains(orientation)
            ? PixelSize(width: height, height: width) : PixelSize(width: width, height: height)
    }
}

/// How a dropped link is pictured: the page's preview image, the site's icon as a badge on the link
/// icon, or the plain link icon.
///
/// A small logo stretched across a tile looks worse than no picture at all, so each kind of artwork has
/// to be large enough for where it is drawn.
public enum LinkArtwork {
    /// Previews fill the 96-point pile, 192 pixels on a Retina display.
    public static let minimumPreviewSide = 200
    /// Longer than 4:1 is a banner, which shrinks to a sliver in a square tile.
    public static let maximumPreviewAspectRatio = 4
    /// A badge covers under half of a 64-point icon; smaller sources turn to mush.
    public static let minimumSiteIconSide = 32

    /// More pixels than this is refused unread: a small file can claim huge dimensions, and decoding it would
    /// take gigabytes of memory.
    public static let maximumPixelCount = 50_000_000.0

    /// The pixel cap is checked first: sizes come from untrusted headers, and multiplying huge ones overflows.
    public static func isUsablePreview(_ size: PixelSize) -> Bool {
        size.pixelCount <= maximumPixelCount && size.shortSide >= minimumPreviewSide
            && Double(size.longSide) <= Double(size.shortSide) * Double(maximumPreviewAspectRatio)
    }

    public static func isUsableSiteIcon(_ size: PixelSize) -> Bool {
        size.pixelCount <= maximumPixelCount && size.shortSide >= minimumSiteIconSide
            && Double(size.longSide) <= Double(size.shortSide) * 2
    }

    /// A downloaded picture, checked and decoded.
    public enum Decoded: Sendable {
        case image(CGImage, PixelSize)
        /// Readable, but `accepting` refused its size.
        case refused(PixelSize)
        case unreadable
    }

    /// Measures the largest picture in `data` (icon files hold several sizes) from its header, checks it with
    /// `accepting`, and only then decodes it, straight to at most `maximumSide` pixels on its long side (EXIF
    /// rotation applied), so a large picture is never held in memory at full size. Smaller pictures keep their
    /// size. Reads the data once. Slow for large pictures: call it off the main thread.
    public static func decode(_ data: Data, maximumSide: Int, accepting: (PixelSize) -> Bool) -> Decoded {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let frame = PixelSize.largestFrame(in: source)
        else { return .unreadable }
        guard accepting(frame.size) else { return .refused(frame.size) }
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumSide,
            ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, frame.index, options).map { .image($0, frame.size) }
            ?? .unreadable
    }
}

/// What a custom file icon Holdall set shows. A page's preview image is content and is drawn like a
/// photo; a site badge is an icon and is drawn like one. Quick Look can't tell them apart, so the kind
/// is recorded on the file (as an extended attribute, which follows the file when it is renamed).
public enum CustomIconKind: String, Sendable {
    case preview
    case icon

    static let attributeName = "io.github.imrajyavardhan12.Holdall.custom-icon"

    public func record(on url: URL) throws {
        try ExtendedAttribute.write(rawValue, named: Self.attributeName, on: url)
    }

    public static func recorded(on url: URL) -> CustomIconKind? {
        ExtendedAttribute.read(named: attributeName, on: url).flatMap(CustomIconKind.init(rawValue:))
    }
}

/// Removes the transparent margin around a picture, such as a link preview fitted into a square icon.
public enum ImageTrimming {
    /// Pixels fainter than this count as transparent (anti-aliased edges, shadows).
    static let alphaThreshold: UInt8 = 8

    /// The smallest rectangle holding every visible pixel, in pixels from the top left, or `nil` when the
    /// image is fully transparent.
    public static func visibleBounds(of image: CGImage) -> CGRect? {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        // The bitmap's first row is the top of the image.
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width where pixels[row + x * 4 + 3] > alphaThreshold {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// `image` without its transparent margin; unchanged when it has none or is fully transparent.
    public static func trimmed(_ image: CGImage) -> CGImage {
        guard let bounds = visibleBounds(of: image),
            bounds.size != CGSize(width: image.width, height: image.height)
        else { return image }
        guard let cropped = image.cropping(to: bounds) else { return image }
        return ownBitmap(of: cropped) ?? cropped
    }

    /// A crop keeps its whole original alive: drawn into a bitmap of its own, only what is visible stays in memory.
    private static func ownBitmap(of image: CGImage) -> CGImage? {
        let space = image.colorSpace.flatMap { $0.supportsOutput ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}
