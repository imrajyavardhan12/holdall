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
/// must never steal focus. This fetcher reads only the page head and one image, with strict size
/// and time limits, through an ephemeral session that stores no cookies or cache.
@MainActor
enum LinkPreviewFetcher {
    /// Overall budget for one link: page plus image.
    static let timeout: TimeInterval = 6
    private static let maximumPageBytes = 4 * 1024 * 1024
    private static let maximumImageBytes = 8 * 1024 * 1024

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpAdditionalHeaders = [
            "User-Agent":
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Holdall/1.0 (link preview)",
            "Accept-Language": Locale.preferredLanguages.prefix(3).joined(separator: ", "),
        ]
        return URLSession(configuration: configuration)
    }()

    static func fetch(_ url: URL) async -> LinkPreview? {
        do {
            let (page, response) = try await download(url, limit: maximumPageBytes)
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
        let (data, response) = try await download(url, limit: maximumImageBytes)
        guard response.mimeType?.hasPrefix("image/") ?? true else { return nil }
        return NSImage(data: data)
    }

    /// Downloads a resource, refusing bodies the server declares larger than `limit`.
    /// Bodies of unknown length are bounded by the session timeout.
    private static func download(_ url: URL, limit: Int) async throws -> (Data, URLResponse) {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        guard data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        return (data, response)
    }
}
