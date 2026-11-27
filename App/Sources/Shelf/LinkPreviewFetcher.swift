import AppKit
import ShelfCore

/// Title and picture of a web page.
struct LinkPreview {
    enum Artwork {
        /// The page's own preview image, large enough to fill a tile.
        case preview(NSImage)
        /// The site's icon, for a badge on the link icon, when the page has no usable preview.
        case siteIcon(NSImage)
    }

    let title: String?
    let artwork: Artwork?
}

/// Fetches a page's preview metadata (title, `og:image`, icon). Requires `network.client` (ADR 0005).
///
/// LinkPresentation is not used: it refuses to fetch for a background (menu-bar) app, and a shelf
/// must never steal focus. Every request goes through ``BoundedDownloader``: public hosts only
/// (pages choose the image and icon URLs, so they must not be able to reach the local network),
/// a size cap enforced while streaming, a timeout, and no cookies or cache.
@MainActor
enum LinkPreviewFetcher {
    /// Budget for each request (the page, then one image).
    static let timeout: TimeInterval = 6
    private static let maximumPageBytes = 4 * 1024 * 1024
    private static let maximumImageBytes = 8 * 1024 * 1024

    private static let headers = [
        "User-Agent":
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Holdall/1.0 (link preview)",
        "Accept-Language": Locale.preferredLanguages.prefix(3).joined(separator: ", "),
    ]

    static func fetch(_ url: URL) async -> LinkPreview? {
        do {
            let (page, response) = try await BoundedDownloader.fetch(
                url, limit: maximumPageBytes, timeout: timeout, headers: headers)
            guard response.mimeType?.contains("html") ?? true else {
                return nil  // Not a web page (a PDF, an image file, ...): no preview metadata.
            }
            let html = String(decoding: page, as: UTF8.self)
            let metadata = LinkMetadataParser.parse(html: html, pageURL: response.url ?? url)
            return LinkPreview(title: metadata.title, artwork: await artwork(for: metadata))
        } catch {
            // Holdall's own reasons name no file or page ("HTTP status 404"); anything else gives only its code.
            let reason = (error as? BoundedDownloader.Failure)?.errorDescription ?? error.logCode
            Log.shelf.notice("Link preview unavailable: \(reason, privacy: .public)")
            return nil
        }
    }

    /// The preview image if it is sharp enough (`LinkArtwork`), else the site icon if that is, else nothing.
    /// A site logo is never stretched into a preview.
    private static func artwork(for metadata: LinkMetadata) async -> LinkPreview.Artwork? {
        if let url = metadata.imageURL,
            let image = await picture(at: url, maximumSide: 1024, accepting: LinkArtwork.isUsablePreview)
        {
            return .preview(image)
        }
        if let url = metadata.iconURL,
            let icon = await picture(at: url, maximumSide: 512, accepting: LinkArtwork.isUsableSiteIcon)
        {
            return .siteIcon(icon)
        }
        return nil
    }

    /// Downloads a picture, then measures, checks and decodes it off the main thread (`LinkArtwork.decode`).
    private static func picture(
        at url: URL, maximumSide: Int, accepting: @escaping @Sendable (PixelSize) -> Bool
    ) async -> NSImage? {
        guard
            let (data, response) = try? await BoundedDownloader.fetch(
                url, limit: maximumImageBytes, timeout: timeout, headers: headers),
            response.mimeType?.hasPrefix("image/") ?? true
        else { return nil }
        let decoded = await Task.detached(priority: .userInitiated) {
            LinkArtwork.decode(data, maximumSide: maximumSide, accepting: accepting)
        }.value
        switch decoded {
        case .image(let image, _):
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        case .refused(let size):
            Log.shelf.notice(
                "Picture refused: \(size.width, privacy: .public)×\(size.height, privacy: .public) is too small, too narrow or too large"
            )
            return nil
        case .unreadable:
            Log.shelf.notice("Picture unreadable")
            return nil
        }
    }
}
