import Foundation

/// Names a picture that arrives as bytes without a file name, as browser drags often do, from what the
/// source says about it. Without this every such picture is "Image", and a shelf of them can't be told apart.
///
/// In order: the name the source suggests; the picture's alt text when it describes something; the file
/// name in its source address (what browsers name it when they save it); the site it came from.
public enum ImageNaming {
    /// Longer names are cut at a word.
    public static let maximumLength = 80

    /// Alt text that says nothing about the picture: what sites put in when the author wrote no description.
    static let placeholderDescriptions: Set<String> = [
        "", "image", "images", "img", "photo", "picture", "pic", "graphic", "thumbnail", "media", "embedded image",
        "untitled", "alt", "no alt text",
    ]

    /// Source file names that say nothing either.
    static let placeholderFileNames: Set<String> = [
        "image", "img", "photo", "picture", "default", "original", "large", "medium", "small", "thumb", "thumbnail",
        "download", "file", "index", "media",
    ]

    /// - Parameters:
    ///   - promisedName: The file name the source suggests, if any.
    ///   - imageHTML: HTML the source offers for the picture; its first `<img>` is the one dragged.
    ///   - pageURL: The page (or link) the picture was dragged from.
    /// - Returns: A name, possibly with an extension (`ItemStorage.imageFileName` makes it match the bytes),
    ///   or `nil` when nothing better than "Image" is known.
    public static func suggestedName(promisedName: String?, imageHTML: String?, pageURL: URL?) -> String? {
        if let promised = promisedName?.trimmingCharacters(in: .whitespacesAndNewlines), !promised.isEmpty {
            return promised
        }
        let image = imageHTML.flatMap(firstImageAttributes(in:))
        if let alt = image?["alt"].map(readableText), isDescriptive(alt) {
            return shortened(alt)
        }
        if let source = image?["src"], let fileName = fileName(inSource: source) {
            return fileName
        }
        // Not an address in brackets ("[fe80::1%25en0]"): no name for a file.
        if let site = pageURL.flatMap(LinkIdentity.site(of:)), !site.hasPrefix("[") {
            return "Image from \(site)"
        }
        return nil
    }

    // MARK: Pieces

    private static func firstImageAttributes(in html: String) -> [String: String]? {
        let scanned = String(html.prefix(256 * 1024))
        guard let range = scanned.range(of: #"<img\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        return LinkMetadataParser.attributes(of: String(scanned[range]))
            .mapValues(LinkMetadataParser.decodeEntities)
    }

    /// Runs of white space (line breaks included) turned into single spaces. Entities are already decoded.
    private static func readableText(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func isDescriptive(_ text: String) -> Bool {
        let normalized = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return !placeholderDescriptions.contains(normalized)
    }

    private static func shortened(_ text: String) -> String {
        guard text.count > maximumLength else { return text }
        let prefix = text.prefix(maximumLength)
        let cut = prefix.lastIndex(of: " ").map { prefix[..<$0] } ?? prefix
        return String(cut).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
    }

    /// The last path component of the picture's address, readable, unless it is a placeholder.
    private static func fileName(inSource source: String) -> String? {
        guard !source.lowercased().hasPrefix("data:"), let url = URL(string: source) else { return nil }
        let name = url.path(percentEncoded: false).split(separator: "/").last.map(String.init) ?? ""
        let base = (name as NSString).deletingPathExtension
        guard base.count >= 2, !placeholderFileNames.contains(base.lowercased()) else { return nil }
        return shortened(name)
    }
}
