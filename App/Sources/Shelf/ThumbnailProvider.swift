import AppKit
import QuickLookThumbnailing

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

        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: scale,
            representationTypes: .thumbnail
        )
        let cgImage: CGImage? = await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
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

    private func cacheKey(for url: URL, side: CGFloat) -> String {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)|\(side)"
    }
}
