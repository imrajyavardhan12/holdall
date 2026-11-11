import Foundation
import UniformTypeIdentifiers

/// What one item shared through the Share menu becomes on a shelf (ADR 0019). The share extension loads each item in
/// the first of `Kind.offered(by:)` that gives something, and forwards `ShareOffer.forwarded(_:itemText:)` to the app
/// as a drop would arrive.
public enum ShareOffer: Equatable, Sendable {
    case file(URL)
    case link(URL)
    /// A picture's bytes and their type identifier.
    case image(Data, type: String)
    case text(String)

    /// A way an item can be asked for, in the order to try them: a file is itself before it is its address or its
    /// contents, as on a drop (files, then pictures, links and text).
    public enum Kind: Equatable, Sendable {
        case fileURL
        case url
        /// The picture type the item registered: a concrete one when it registered one.
        case image(type: String)
        /// The plain text type the item registered. An item asked for a type it didn't register gives nothing.
        case text(type: String)

        public var typeIdentifier: String {
            switch self {
            case .fileURL: UTType.fileURL.identifier
            case .url: UTType.url.identifier
            case .image(let type): type
            case .text(let type): type
            }
        }

        /// The kinds to try for an item that registered `types`, in order.
        public static func offered(by types: [String]) -> [Kind] {
            let known = types.compactMap { UTType($0) }
            var kinds: [Kind] = []
            if known.contains(where: { $0.conforms(to: .fileURL) }) { kinds.append(.fileURL) }
            // A shared file registers `public.url` too: asked for that way, it still comes back a file.
            if known.contains(where: { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) }) { kinds.append(.url) }
            let images = known.filter { $0.conforms(to: .image) }
            if let image = images.first(where: { $0 != .image }) ?? images.first {
                kinds.append(.image(type: image.identifier))
            }
            // Plain text only: rich text and web pages would land on a shelf as their markup.
            if let text = known.first(where: { $0.conforms(to: .plainText) }) {
                kinds.append(.text(type: text.identifier))
            }
            return kinds
        }
    }

    /// What the system handed over for an item: it answers the same request with an address, bytes or a string,
    /// depending on the app that shared.
    public enum Loaded: Equatable, Sendable {
        case url(URL)
        case data(Data)
        case string(String)
        /// A picture handed over as an object, as TIFF bytes.
        case picture(Data)
    }

    /// What `loaded`, asked for as `kind`, puts on a shelf, or `nil` when it is nothing a shelf takes (the next kind
    /// is tried).
    public init?(loaded: Loaded, as kind: Kind) {
        switch kind {
        case .fileURL, .url:
            guard let url = Self.url(in: loaded) else { return nil }
            if url.isFileURL {
                self = .file(url)
            } else if kind == .url, ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil {
                self = .link(url)
            } else {
                return nil
            }
        case .image(let type):
            switch loaded {
            case .url(let url) where url.isFileURL: self = .file(url)
            case .data(let data) where !data.isEmpty:
                // "Some picture" names no file type: the bytes say which, or it isn't one a shelf can name.
                guard let type = type == UTType.image.identifier ? Self.imageType(of: data) : type else { return nil }
                self = .image(data, type: type)
            case .picture(let data) where !data.isEmpty: self = .image(data, type: UTType.tiff.identifier)
            default: return nil
            }
        case .text:
            let text: String? =
                switch loaded {
                case .string(let string): string
                case .data(let data): String(data: data, encoding: .utf8)
                default: nil
                }
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self = .text(text)
        }
    }

    /// The picture type `data` begins as, for the common ones.
    static func imageType(of data: Data) -> String? {
        let signatures: [([UInt8], UTType)] = [
            ([0x89, 0x50, 0x4E, 0x47], .png), ([0xFF, 0xD8, 0xFF], .jpeg), ([0x47, 0x49, 0x46, 0x38], .gif),
            ([0x49, 0x49, 0x2A, 0x00], .tiff), ([0x4D, 0x4D, 0x00, 0x2A], .tiff),
        ]
        return signatures.first { data.starts(with: $0.0) }?.1.identifier
    }

    private static func url(in loaded: Loaded) -> URL? {
        switch loaded {
        case .url(let url): url
        case .data(let data): URL(dataRepresentation: data, relativeTo: nil)?.absoluteURL
        case .string(let string): URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines))
        case .picture: nil
        }
    }

    /// What goes to the app for a whole share.
    public enum Forwarded: Equatable, Sendable {
        case files([URL])
        case image(Data, type: String)
        case links([URL])
        case text(String)
    }

    /// One kind of thing per share, as a drop gives one kind per shelf: files if there are any, else the first
    /// picture, else links, else text (the items' own, or `itemText`, what the sharing app said about the share).
    /// `nil` when there is nothing a shelf takes.
    public static func forwarded(_ offers: [ShareOffer], itemText: String? = nil) -> Forwarded? {
        var files: [URL] = []
        var links: [URL] = []
        var texts: [String] = []
        var image: Forwarded?
        for offer in offers {
            switch offer {
            case .file(let url): if !files.contains(url) { files.append(url) }
            case .link(let url): if !links.contains(url) { links.append(url) }
            case .text(let text): texts.append(text)
            case .image(let data, let type): if image == nil { image = .image(data, type: type) }
            }
        }
        if !files.isEmpty { return .files(files) }
        if let image { return image }
        if !links.isEmpty { return .links(links) }
        if !texts.isEmpty { return .text(texts.joined(separator: "\n")) }
        if let itemText, !itemText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .text(itemText) }
        return nil
    }
}
