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

    public init(byteCount: Int64? = nil, pixelSize: PixelSize? = nil, childCount: Int? = nil, linkURL: URL? = nil) {
        self.byteCount = byteCount
        self.pixelSize = pixelSize
        self.childCount = childCount
        self.linkURL = linkURL
    }

    /// Reads everything known about `url`. Folder sizes take a while: call it off the main thread.
    /// It stops with `CancellationError` when the calling task is cancelled.
    public static func read(_ url: URL) throws -> ItemFacts {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .contentTypeKey])
        var facts = ItemFacts(byteCount: try FolderContents.totalSize(of: url))
        if values.isDirectory == true, values.isPackage != true {
            facts.childCount = try? FolderContents.children(of: url).count
        } else if let type = values.contentType {
            if type.conforms(to: .image) {
                facts.pixelSize = PixelSize.ofImage(at: url)
            } else if ShelfItem.isLinkFile(url) {
                facts.linkURL = linkAddress(in: url)
            }
        }
        return facts
    }

    /// The `URL` entry of a `.webloc` / `.inetloc` property list.
    static func linkAddress(in file: URL) -> URL? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count < 64 * 1024,
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let string = plist["URL"] as? String
        else { return nil }
        return URL(string: string)
    }

    // MARK: Describing

    /// One short line for a grid tile.
    public var summary: String {
        if let linkURL { return Self.site(of: linkURL) }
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

    /// The host without a leading "www.".
    private static func site(of url: URL) -> String {
        let host = url.host(percentEncoded: false) ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Host and path, readable: no scheme, no trailing slash, percent escapes decoded.
    private static func address(of url: URL) -> String {
        guard url.host(percentEncoded: false) != nil else { return url.absoluteString }
        var path = url.path(percentEncoded: false)
        while path.hasSuffix("/") { path.removeLast() }
        return site(of: url) + path
    }
}
