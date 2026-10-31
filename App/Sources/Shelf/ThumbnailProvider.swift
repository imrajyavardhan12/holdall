import AppKit
import QuickLookThumbnailing
import ShelfCore

/// Produces content previews for files (photos, PDFs, videos, documents) via Quick Look.
///
/// Results are cached by path, modification date, and size, so re-rendering a shelf or
/// reopening a restored one doesn't regenerate thumbnails.
@MainActor
final class ThumbnailProvider {
    private let cache = NSCache<NSString, NSImage>()

    init() {
        cache.countLimit = 300
    }

    /// Returns a content thumbnail, or `nil` when the file has none (Quick Look would only
    /// return its generic icon). Callers fall back to the file's icon.
    func thumbnail(for url: URL, side: CGFloat, scale: CGFloat) async -> NSImage? {
        let key = cacheKey(for: url, side: side) as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        switch CustomIconKind.recorded(on: url) {
        case .icon:
            // A site badge Holdall drew is an icon: Quick Look would return it as if it were content.
            return nil
        case .preview:
            // A link's preview image, stored as its icon. Quick Look only returns a small copy of it.
            let image = linkPreview(for: url, side: side, scale: scale)
            if let image { cache.setObject(image, forKey: key) }
            return image
        case nil:
            break
        }

        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: scale,
            representationTypes: .thumbnail
        )
        let cgImage: CGImage? = await withCheckedContinuation { continuation in
            // Quick Look may answer on any queue: `@Sendable`, so it isn't main-actor isolated (a Swift 6 trap).
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable representation, _ in
                continuation.resume(returning: representation?.cgImage)
            }
        }
        guard let cgImage else { return nil }

        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(
                width: CGFloat(cgImage.width) / scale,
                height: CGFloat(cgImage.height) / scale))
        cache.setObject(image, forKey: key)
        return image
    }

    /// The full-resolution icon, without the margin that fitted it into a square (`LinkIcon.fitted`).
    private func linkPreview(for url: URL, side: CGFloat, scale: CGFloat) -> NSImage? {
        var rect = NSRect(x: 0, y: 0, width: side * scale, height: side * scale)
        guard
            let icon = NSWorkspace.shared.icon(forFile: url.path).cgImage(
                forProposedRect: &rect, context: nil, hints: nil)
        else { return nil }
        let trimmed = ImageTrimming.trimmed(icon)
        return NSImage(
            cgImage: trimmed,
            size: NSSize(width: CGFloat(trimmed.width) / scale, height: CGFloat(trimmed.height) / scale))
    }

    /// The file's icon, sized for a `side`-point view. File icons come at a nominal 32 points; drawn larger
    /// without resizing, custom icons (link artwork) use their 64-pixel version and look soft.
    static func icon(for url: URL, side: CGFloat) -> NSImage {
        // A copy: the workspace may hand out a shared image, and the pile and the list size it differently.
        let icon = NSWorkspace.shared.icon(forFile: url.path).copy() as? NSImage ?? NSImage()
        icon.size = NSSize(width: side, height: side)
        return icon
    }

    private func cacheKey(for url: URL, side: CGFloat) -> String {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)|\(side)"
    }
}
