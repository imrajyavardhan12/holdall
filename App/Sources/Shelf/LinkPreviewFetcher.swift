import AppKit
import ShelfCore

/// Title and preview image of a web page.
struct LinkPreview {
    let title: String?
    let image: NSImage?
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

            var image: NSImage?
            for candidate in [metadata.imageURL, metadata.iconURL].compactMap({ $0 }) where image == nil {
                image = try? await downloadImage(candidate)
            }
            return LinkPreview(title: metadata.title, image: image)
        } catch {
            Log.shelf.notice("Link preview unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func downloadImage(_ url: URL) async throws -> NSImage? {
        let (data, response) = try await BoundedDownloader.fetch(
            url, limit: maximumImageBytes, timeout: timeout, headers: headers)
        guard response.mimeType?.hasPrefix("image/") ?? true else { return nil }
        return NSImage(data: data)
    }
}
