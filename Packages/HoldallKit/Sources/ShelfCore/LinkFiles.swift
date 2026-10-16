import Foundation

/// When two dropped links are the same address, so a shelf holds each link once.
public enum LinkIdentity {
    /// The address with its spelling normalized: scheme and host lowercased, default ports and an empty
    /// path dropped. Path, query and fragment are kept as they are, since they can pick different content.
    public static func key(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return url.absoluteString
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if (components.scheme == "https" && components.port == 443)
            || (components.scheme == "http" && components.port == 80)
        {
            components.port = nil
        }
        if components.host != nil, components.percentEncodedPath.isEmpty {
            components.percentEncodedPath = "/"
        }
        return components.string ?? url.absoluteString
    }

    /// Dropped links sorted against a shelf.
    public struct Sorted: Sendable {
        /// Links to add, each once, with their keys.
        public var fresh: [(url: URL, key: String)] = []
        /// Shelf items that already hold one of the dropped links.
        public var alreadyOnShelf: Set<UUID> = []
        /// Whether any dropped link is on the shelf already or still loading from an earlier drop.
        public var hasRepeats = false
    }

    /// Sorts dropped links into new ones and repeats. The same link twice within one drop counts once and
    /// is not a repeat: some sources write a link in more than one form.
    ///
    /// - Parameters:
    ///   - onShelf: Keys of the links on the shelf, with the items holding them.
    ///   - loading: Keys of links from earlier drops whose files are still being made.
    public static func sort(_ urls: [URL], onShelf: [String: UUID], loading: Set<String>) -> Sorted {
        var sorted = Sorted()
        var seen: Set<String> = []
        for url in urls {
            let key = key(for: url)
            guard seen.insert(key).inserted else { continue }
            if let existing = onShelf[key] {
                sorted.alreadyOnShelf.insert(existing)
                sorted.hasRepeats = true
            } else if loading.contains(key) {
                sorted.hasRepeats = true
            } else {
                sorted.fresh.append((url, key))
            }
        }
        return sorted
    }
}

/// Where a link leads after redirects, when that is another site: a shortened `t.co` or `bit.ly` link says
/// nothing about where it goes. Recorded on the link file (an extended attribute, which follows the file);
/// the file itself keeps the address that was dropped.
public enum LinkDestination {
    static let attributeName = "io.github.imrajyavardhan12.Holdall.destination"

    /// Whether `destination` is on a different site than `link` ("www." and the scheme don't count).
    public static func isWorthRecording(_ destination: URL, for link: URL) -> Bool {
        site(of: destination) != site(of: link)
    }

    public static func record(_ destination: URL, on file: URL) throws {
        try ExtendedAttribute.write(destination.absoluteString, named: attributeName, on: file)
    }

    public static func recorded(on file: URL) -> URL? {
        ExtendedAttribute.read(named: attributeName, on: file).flatMap(URL.init(string:))
    }

    private static func site(of url: URL) -> String? {
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Small strings Holdall keeps on its own files as extended attributes.
enum ExtendedAttribute {
    /// Values are short (a keyword or an address); anything longer is not ours.
    static let maximumLength = 8 * 1024

    static func write(_ value: String, named name: String, on file: URL) throws {
        let data = Data(value.utf8)
        let result = file.withUnsafeFileSystemRepresentation { path in
            data.withUnsafeBytes { bytes in setxattr(path, name, bytes.baseAddress, bytes.count, 0, 0) }
        }
        guard result == 0 else {
            throw CocoaError(
                .fileWriteUnknown, userInfo: [NSURLErrorKey: file, NSUnderlyingErrorKey: POSIXError(errno)])
        }
    }

    static func read(named name: String, on file: URL) -> String? {
        file.withUnsafeFileSystemRepresentation { path -> String? in
            let length = getxattr(path, name, nil, 0, 0, 0)
            guard length > 0, length <= maximumLength else { return nil }
            var buffer = [UInt8](repeating: 0, count: length)
            let read = getxattr(path, name, &buffer, length, 0, 0)
            guard read > 0 else { return nil }
            return String(decoding: buffer.prefix(read), as: UTF8.self)
        }
    }
}

extension POSIXError {
    fileprivate init(_ code: Int32) {
        self.init(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
