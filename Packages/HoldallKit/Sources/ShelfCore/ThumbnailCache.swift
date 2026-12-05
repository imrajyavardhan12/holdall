import AppKit

/// Previews and file icons no shelf may be showing, so reopening a shelf shows its previews at once. Limited by the bytes they
/// take, not how many there are: it outlives every shelf, so what it holds is memory the app keeps at rest. One that
/// falls out is made again in about 20 ms (10 ms for a link's preview), which is why a small limit is enough.
@MainActor
public final class ThumbnailCache {
    /// About 55 Quick Look thumbnails as a pile shows them on a Retina screen, fewer link previews, which are larger.
    /// Measured for Quick Look thumbnails shown on screen, each takes about twice its bytes in the app's footprint.
    public static let defaultByteLimit = 8 * 1024 * 1024

    /// What was made for a file: its content preview, or its own icon when it has none, and the file's
    /// `FileLook.changed` when it was made, to tell whether it still shows the file as it is.
    public struct Entry {
        public let image: NSImage
        public let isPreview: Bool
        public let changed: Date?

        public init(image: NSImage, isPreview: Bool, changed: Date?) {
            self.image = image
            self.isPreview = isPreview
            self.changed = changed
        }
    }

    private final class Box {
        let entry: Entry

        init(_ entry: Entry) {
            self.entry = entry
        }
    }

    private let entries = NSCache<NSString, Box>()

    public init(byteLimit: Int = ThumbnailCache.defaultByteLimit) {
        entries.totalCostLimit = byteLimit
    }

    /// Entries differ by file, by size and by the screen they are drawn for. One made before the file last changed
    /// stays under the same key, so it can be shown until a new one is made.
    public static func key(path: String, side: CGFloat, scale: CGFloat) -> String {
        "\(path)|\(side)|\(scale)"
    }

    public func entry(forKey key: String) -> Entry? {
        entries.object(forKey: key as NSString)?.entry
    }

    public func removeEntry(forKey key: String) {
        entries.removeObject(forKey: key as NSString)
    }

    /// `pixels` is the bitmap the entry's image draws: what it holds is charged, so deep-colour pictures count for what
    /// they take.
    public func insert(_ entry: Entry, pixels: CGImage, forKey key: String) {
        entries.setObject(Box(entry), forKey: key as NSString, cost: pixels.bytesPerRow * pixels.height)
    }
}
