import AppKit

/// Thumbnails no shelf may be showing, so reopening a shelf shows its previews at once. Limited by the bytes they
/// take, not how many there are: it outlives every shelf, so what it holds is memory the app keeps at rest. One that
/// falls out is made again in about 20 ms (10 ms for a link's preview), which is why a small limit is enough.
@MainActor
public final class ThumbnailCache {
    /// About 55 Quick Look thumbnails as a pile shows them on a Retina screen, fewer link previews, which are larger.
    /// Measured for Quick Look thumbnails shown on screen, each takes about twice its bytes in the app's footprint.
    public static let defaultByteLimit = 8 * 1024 * 1024

    private let images = NSCache<NSString, NSImage>()

    public init(byteLimit: Int = ThumbnailCache.defaultByteLimit) {
        images.totalCostLimit = byteLimit
    }

    /// Thumbnails differ by file (its path and when it changed), by size and by the screen they are drawn for.
    public static func key(path: String, modified: TimeInterval?, side: CGFloat, scale: CGFloat) -> String {
        "\(path)|\(modified ?? 0)|\(side)|\(scale)"
    }

    public func image(forKey key: String) -> NSImage? {
        images.object(forKey: key as NSString)
    }

    /// `pixels` is the bitmap `image` draws: what it holds is charged, so deep-colour pictures count for what they take.
    public func insert(_ image: NSImage, pixels: CGImage, forKey key: String) {
        images.setObject(image, forKey: key as NSString, cost: pixels.bytesPerRow * pixels.height)
    }
}
