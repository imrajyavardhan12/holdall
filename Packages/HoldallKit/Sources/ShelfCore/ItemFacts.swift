import Foundation
import UniformTypeIdentifiers

/// What the item list says about an item beyond its name: size, pixel dimensions, folder contents or
/// link address. Each part is optional because each is learned separately (or not at all).
public struct ItemFacts: Equatable, Sendable {
    public var byteCount: Int64?
    public var pixelSize: PixelSize?
    /// Visible items directly inside a folder.
    public var childCount: Int?
    /// Where a link file points.
    public var linkURL: URL?

    public init(
        byteCount: Int64? = nil, pixelSize: PixelSize? = nil, childCount: Int? = nil, linkURL: URL? = nil
    ) {
        self.byteCount = byteCount
        self.pixelSize = pixelSize
        self.childCount = childCount
        self.linkURL = linkURL
    }

    /// Reads everything known about `url`. Folder sizes take a while, and a volume that stops responding can
    /// block it indefinitely: call it on ``BlockingIO/itemFacts``. It stops with `CancellationError` once
    /// `cancellation` says so.
    public static func read(_ url: URL, cancellation: Cancellation) throws -> ItemFacts {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .contentTypeKey])
        var facts = ItemFacts(byteCount: try FolderContents.totalSize(of: url, cancellation: cancellation))
        // A listing or an image read can't be interrupted once started, so don't start one nobody waits for.
        try cancellation.checkCancellation()
        if values.isDirectory == true, values.isPackage != true {
            facts.childCount = try? FolderContents.children(of: url).count
        } else if let type = values.contentType {
            if type.conforms(to: .image) {
                facts.pixelSize = PixelSize.ofImage(at: url)
            } else if ShelfItem.isLinkFile(url) {
                facts.linkURL = ShelfItem.linkAddress(of: url)
            }
        }
        return facts
    }

    // MARK: Describing

    /// One short line for a grid tile.
    public var summary: String {
        if let linkURL { return Self.siteAndPort(of: linkURL) ?? linkURL.absoluteString }
        if let childCount { return Self.itemCount(childCount) }
        return join([pixelSize.map(Self.dimensions), byteCount.map(Self.bytes)])
    }

    /// The line under a list row's name, starting with the item's kind.
    public func detail(kind: String) -> String {
        if let linkURL { return Self.address(of: linkURL) }
        let count = childCount.flatMap { $0 > 0 ? Self.itemCount($0) : nil }
        return join([kind, count, pixelSize.map(Self.dimensions), byteCount.map(Self.bytes)])
    }

    private func join(_ parts: [String?]) -> String {
        parts.compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    private static func itemCount(_ count: Int) -> String {
        switch count {
        case 0: "Empty"
        case 1: "1 item"
        default: "\(count) items"
        }
    }

    private static func dimensions(_ size: PixelSize) -> String { "\(size.width)×\(size.height)" }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// The site as `LinkIdentity.site` shows it, with any port other than http(s)'s default: `trusted.com:8443`
    /// mustn't pass for the usual service.
    private static func siteAndPort(of url: URL) -> String? {
        guard let site = LinkIdentity.site(of: url) else { return nil }
        let port = url.port.flatMap { LinkIdentity.isDefaultPort($0, scheme: url.scheme) ? nil : ":\($0)" } ?? ""
        return site + port
    }

    /// Site, port and path, readable: no scheme, no trailing slash, percent escapes decoded unless that shows
    /// invisible characters or structure the path doesn't have, or doesn't decode.
    private static func address(of url: URL) -> String {
        guard let site = siteAndPort(of: url) else { return url.absoluteString }
        let encoded = url.path(percentEncoded: true)
        let decoded = url.path(percentEncoded: false)
        let lowercased = encoded.lowercased()
        let keepsEncoded =
            escapedStructure.contains { lowercased.contains($0) } || LinkIdentity.hasInvisibleCharacters(decoded)
            || decoded.unicodeScalars.contains(where: isLookalikeOfStructure)
            // Foundation returns an empty path for escapes that aren't UTF-8.
            || (decoded.isEmpty && !encoded.isEmpty)
        var path = keepsEncoded ? encoded : decoded
        while path.hasSuffix("/") { path.removeLast() }
        return site + path
    }

    /// `/`, `\`, `.`, `?`, `#` and `%`: decoded, they would read as path segments (`..`), a query, a fragment or
    /// another escape.
    private static let escapedStructure = ["%2f", "%5c", "%2e", "%3f", "%23", "%25"]

    /// Punctuation, symbols and spaces beyond ASCII: many look like delimiters (`∕`, `／`, `․`, `？`). Letters,
    /// marks and digits in any script read as words, so they are still shown decoded.
    private static func isLookalikeOfStructure(_ scalar: Unicode.Scalar) -> Bool {
        guard !scalar.isASCII else { return false }
        return switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
            .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol,
            .spaceSeparator:
            true
        default:
            false
        }
    }
}
