import Foundation

/// Preview metadata a web page declares about itself.
public struct LinkMetadata: Equatable, Sendable {
    public var title: String?
    /// Large preview image (`og:image`, `twitter:image`).
    public var imageURL: URL?
    /// Site icon (`apple-touch-icon`, `icon`), or `/favicon.ico` when none is declared.
    public var iconURL: URL?
}

/// Extracts Open Graph / Twitter card / HTML metadata from a page's markup.
///
/// Deliberately small: it reads `<meta>`, `<link>` and `<title>` tags with tolerant patterns
/// rather than building a DOM, which is enough for the head section every preview needs and keeps
/// the parser fast, dependency-free, and testable.
public enum LinkMetadataParser {
    /// Only the start of a document is scanned; preview tags live in `<head>`. Some heads are huge
    /// (YouTube inlines ~770 KB of script before its Open Graph tags), so the limit is generous.
    static let scanLimit = 2 * 1024 * 1024

    public static func parse(html: String, pageURL: URL) -> LinkMetadata {
        let head = headSection(of: html)
        var properties: [String: String] = [:]
        for tag in matches(of: #"<meta\b[^>]*>"#, in: head) {
            let attributes = attributes(of: tag)
            guard let key = (attributes["property"] ?? attributes["name"])?.lowercased(),
                let content = attributes["content"], !content.isEmpty
            else { continue }
            properties[key] = properties[key] ?? content  // First declaration wins.
        }

        let title = (properties["og:title"] ?? properties["twitter:title"] ?? documentTitle(in: head))
            .map(decodeEntities)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }

        let imageValue = ["og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src"]
            .lazy.compactMap { properties[$0] }.first
        let imageURL = imageValue.flatMap { resolve(decodeEntities($0), against: pageURL) }

        return LinkMetadata(title: title, imageURL: imageURL, iconURL: iconURL(in: head, pageURL: pageURL))
    }

    // MARK: Pieces

    private static func headSection(of html: String) -> String {
        let prefix = String(html.prefix(scanLimit))
        if let end = prefix.range(of: "</head>", options: .caseInsensitive) {
            return String(prefix[..<end.lowerBound])
        }
        return prefix
    }

    private static func documentTitle(in head: String) -> String? {
        guard
            let match = head.range(
                of: #"<title\b[^>]*>([\s\S]*?)</title>"#, options: [.regularExpression, .caseInsensitive])
        else { return nil }
        let tag = String(head[match])
        guard let open = tag.firstIndex(of: ">"), let close = tag.range(of: "</", options: .backwards) else {
            return nil
        }
        return String(tag[tag.index(after: open)..<close.lowerBound])
    }

    private static func iconURL(in head: String, pageURL: URL) -> URL? {
        var best: (rank: Int, href: String)?
        for tag in matches(of: #"<link\b[^>]*>"#, in: head) {
            let attributes = attributes(of: tag)
            guard let rel = attributes["rel"]?.lowercased(), let href = attributes["href"], !href.isEmpty else {
                continue
            }
            let rank: Int
            if rel.contains("apple-touch-icon") {
                rank = 2  // Large, square, and opaque: looks best on a shelf.
            } else if rel.split(separator: " ").contains("icon") {
                rank = 1
            } else {
                continue
            }
            if rank > (best?.rank ?? 0) {
                best = (rank, href)
            }
        }
        if let best, let url = resolve(decodeEntities(best.href), against: pageURL) {
            return url
        }
        return URL(string: "/favicon.ico", relativeTo: pageURL)?.absoluteURL
    }

    /// Resolves a possibly relative reference and keeps only web URLs.
    static func resolve(_ reference: String, against pageURL: URL) -> URL? {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed, relativeTo: pageURL)?.absoluteURL,
            ["http", "https"].contains(url.scheme?.lowercased())
        else { return nil }
        return url
    }

    private static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// Parses `name="value"`, `name='value'`, and `name=value` attributes. Names are lowercased.
    static func attributes(of tag: String) -> [String: String] {
        let pattern = #"([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        var result: [String: String] = [:]
        for match in regex.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)) {
            guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
            let value = (2...4).lazy.compactMap { Range(match.range(at: $0), in: tag) }.first.map { String(tag[$0]) }
            result[tag[nameRange].lowercased()] = value ?? ""
        }
        return result
    }

    /// Decodes the HTML entities that commonly appear in titles and URLs.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&"),
            let regex = try? NSRegularExpression(pattern: #"&(#[xX][0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);"#)
        else { return text }
        let named: [String: String] = [
            "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " ",
        ]
        // One pass over the original text, so a decoded "&" never starts another entity ("&amp;lt;" is "&lt;").
        var result = ""
        var position = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let body = Range(match.range(at: 1), in: text) else {
                continue
            }
            result += text[position..<whole.lowerBound]
            position = whole.upperBound
            let name = text[body]
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let value = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                if let value, let scalar = Unicode.Scalar(value) {
                    result.append(Character(scalar))
                    continue
                }
            } else if let character = named[name.lowercased()] {
                result += character
                continue
            }
            result += text[whole]  // Unknown entity: left as written.
        }
        result += text[position...]
        return result
    }
}
