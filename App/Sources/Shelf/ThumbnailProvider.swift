import AppKit
import QuickLookThumbnailing
import ShelfCore

/// Produces content previews for files (photos, PDFs, videos, documents) via Quick Look.
///
/// Recent results are kept by path, modification date, and size (`ThumbnailCache`), so re-rendering a shelf or
/// reopening a restored one usually doesn't regenerate them.
@MainActor
final class ThumbnailProvider {
    private let cache = ThumbnailCache()
    /// Quick Look requests on their way, by load, so a cancelled load can cancel its request from the main actor.
    private var requests: [UUID: QLThumbnailGenerator.Request] = [:]

    /// Returns a content thumbnail, or `nil` when the file has none (Quick Look would only
    /// return its generic icon). Callers fall back to the file's icon.
    func thumbnail(for url: URL, side: CGFloat, scale: CGFloat) async -> NSImage? {
        let key = cacheKey(for: url, side: side, scale: scale)
        if let cached = cache.image(forKey: key) {
            return cached
        }

        switch CustomIconKind.recorded(on: url) {
        case .icon:
            // A site badge Holdall drew is an icon: Quick Look would return it as if it were content.
            return nil
        case .preview:
            // A link's preview image, stored as its icon. Quick Look only returns a small copy of it.
            return linkPreview(for: url, side: side, scale: scale).map { keep($0, scale: scale, forKey: key) }
        case nil:
            break
        }

        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: scale,
            representationTypes: .thumbnail
        )
        #if DEBUG
            Self.debugRequestsRunning += 1
            defer { Self.debugRequestsRunning -= 1 }
        #endif
        // A preview scrolled far past is cancelled (`PreviewKeeping`), and so is Quick Look's work on it, which then
        // answers with an error: scrolling through thousands of pictures makes only the previews it stops at.
        let id = UUID()
        let cgImage: CGImage? = await withTaskCancellationHandler {
            requests[id] = request
            defer { requests[id] = nil }
            return await withCheckedContinuation { continuation in
                // Quick Look may answer on any queue: `@Sendable`, so it isn't main-actor isolated (a Swift 6 trap).
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable representation, _ in
                    continuation.resume(returning: representation?.cgImage)
                }
            }
        } onCancel: {
            // From any thread, so only the load's ID crosses over: Quick Look's types aren't Sendable in every SDK
            // this builds with. A load cancelled before it asked finds its request here once it has.
            Task { @MainActor [weak self] in self?.cancelRequest(id) }
        }
        return cgImage.map { keep($0, scale: scale, forKey: key) }
    }

    private func cancelRequest(_ id: UUID) {
        guard let request = requests[id] else { return }
        #if DEBUG
            Self.debugRequestsCancelled += 1
        #endif
        QLThumbnailGenerator.shared.cancel(request)
    }

    #if DEBUG
        /// Quick Look requests made and not yet answered, by every provider: a cancelled one that is never answered
        /// stays counted.
        static var debugRequestsRunning = 0
        /// Quick Look requests cancelled while on their way.
        static var debugRequestsCancelled = 0
    #endif

    private func keep(_ cgImage: CGImage, scale: CGFloat, forKey key: String) -> NSImage {
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale))
        cache.insert(image, pixels: cgImage, forKey: key)
        return image
    }

    /// The full-resolution icon, without the margin that fitted it into a square (`LinkIcon.fitted`).
    private func linkPreview(for url: URL, side: CGFloat, scale: CGFloat) -> CGImage? {
        var rect = NSRect(x: 0, y: 0, width: side * scale, height: side * scale)
        guard
            let icon = NSWorkspace.shared.icon(forFile: url.path).cgImage(
                forProposedRect: &rect, context: nil, hints: nil)
        else { return nil }
        return ImageTrimming.trimmed(icon)
    }

    /// The file's icon, sized for a `side`-point view. File icons come at a nominal 32 points; drawn larger
    /// without resizing, custom icons (link artwork) use their 64-pixel version and look soft.
    static func icon(for url: URL, side: CGFloat) -> NSImage {
        // A copy: the workspace may hand out a shared image, and the pile and the list size it differently.
        let icon = NSWorkspace.shared.icon(forFile: url.path).copy() as? NSImage ?? NSImage()
        icon.size = NSSize(width: side, height: side)
        return icon
    }

    private func cacheKey(for url: URL, side: CGFloat, scale: CGFloat) -> String {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return ThumbnailCache.key(path: url.path, modified: modified?.timeIntervalSince1970, side: side, scale: scale)
    }
}
