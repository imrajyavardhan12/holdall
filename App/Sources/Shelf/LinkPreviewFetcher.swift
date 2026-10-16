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
    /// The address the page was finally served from, after redirects.
    let destination: URL?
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
                // Not a web page (a PDF, an image file, ...): no preview metadata, but still where it led.
                return LinkPreview(title: nil, artwork: nil, destination: response.url)
            }
            let html = String(decoding: page, as: UTF8.self)
            let metadata = LinkMetadataParser.parse(html: html, pageURL: response.url ?? url)

            return LinkPreview(
                title: metadata.title, artwork: await artwork(for: metadata), destination: response.url)
        } catch {
            Log.shelf.notice("Link preview unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The preview image if it is sharp enough (`LinkArtwork`), else the site icon if that is, else nothing.
    /// A site logo is never stretched into a preview.
    private static func artwork(for metadata: LinkMetadata) async -> LinkPreview.Artwork? {
        if let url = metadata.imageURL, let (image, size) = try? await downloadImage(url) {
            if LinkArtwork.isUsablePreview(size) { return .preview(image) }
            Log.shelf.notice(
                "Preview image too small or narrow (\(size.width, privacy: .public)×\(size.height, privacy: .public))")
        }
        if let url = metadata.iconURL, let (image, size) = try? await downloadImage(url),
            LinkArtwork.isUsableSiteIcon(size)
        {
            return .siteIcon(image)
        }
        return nil
    }

    private static func downloadImage(_ url: URL) async throws -> (NSImage, PixelSize)? {
        let (data, response) = try await BoundedDownloader.fetch(
            url, limit: maximumImageBytes, timeout: timeout, headers: headers)
        guard response.mimeType?.hasPrefix("image/") ?? true, let size = PixelSize.largest(in: data),
            let image = NSImage(data: data)
        else { return nil }
        return (image, size)
    }
}
