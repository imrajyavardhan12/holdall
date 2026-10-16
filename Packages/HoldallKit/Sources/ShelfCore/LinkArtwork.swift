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
    var longSide: Int { max(width, height) }
}

extension PixelSize {
    /// The largest image in `data` (icon files hold several sizes), or `nil` if it isn't an image.
    public static func largest(in data: Data) -> PixelSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return (0..<CGImageSourceGetCount(source))
            .compactMap { size(of: source, at: $0, applyingOrientation: false) }
            .max { $0.width * $0.height < $1.width * $1.height }
    }

    /// The size an image file is displayed at (EXIF rotation applied), read from its header.
    public static func ofImage(at url: URL) -> PixelSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
            CGImageSourceGetCount(source) > 0
        else { return nil }
        return size(of: source, at: CGImageSourceGetPrimaryImageIndex(source), applyingOrientation: true)
    }

    private static func size(of source: CGImageSource, at index: Int, applyingOrientation: Bool) -> PixelSize? {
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

    public static func isUsablePreview(_ size: PixelSize) -> Bool {
        size.shortSide >= minimumPreviewSide && size.longSide <= size.shortSide * maximumPreviewAspectRatio
    }

    public static func isUsableSiteIcon(_ size: PixelSize) -> Bool {
        size.shortSide >= minimumSiteIconSide && size.longSide <= size.shortSide * 2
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
        let value = Data(rawValue.utf8)
        let result = url.withUnsafeFileSystemRepresentation { path in
            value.withUnsafeBytes { bytes in
                setxattr(path, Self.attributeName, bytes.baseAddress, bytes.count, 0, 0)
            }
        }
        guard result == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url]) }
    }

    public static func recorded(on url: URL) -> CustomIconKind? {
        url.withUnsafeFileSystemRepresentation { path -> CustomIconKind? in
            var buffer = [UInt8](repeating: 0, count: 16)
            let length = getxattr(path, attributeName, &buffer, buffer.count, 0, 0)
            guard length > 0 else { return nil }
            return CustomIconKind(rawValue: String(decoding: buffer.prefix(length), as: UTF8.self))
        }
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
        return image.cropping(to: bounds) ?? image
    }
}
