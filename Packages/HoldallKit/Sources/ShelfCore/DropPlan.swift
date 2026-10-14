import Foundation
import UniformTypeIdentifiers

/// What a drag offers, reduced to the facts needed to choose a representation.
///
/// Reading a pasteboard is I/O; choosing among its representations is pure logic. Keeping the two
/// apart lets the choice be tested against recorded real-world drags (Safari, Chromium, Photos).
public struct PasteboardSnapshot: Equatable, Sendable {
    /// Real file URLs (Finder and most apps).
    public var fileURLs: [URL] = []
    /// One entry per file promise, listing the content types it promises to deliver.
    public var promiseContentTypes: [[UTType]] = []
    /// Image representations offered inline, in the order the source listed them.
    public var inlineImageTypes: [UTType] = []
    /// `http`/`https` URLs. For an image drag this is usually the page, not the image.
    public var webLinks: [URL] = []
    public var text: String?
    /// File name a promise source suggests, such as `photo.jpg`.
    public var suggestedFileName: String?

    public init(
        fileURLs: [URL] = [],
        promiseContentTypes: [[UTType]] = [],
        inlineImageTypes: [UTType] = [],
        webLinks: [URL] = [],
        text: String? = nil,
        suggestedFileName: String? = nil
    ) {
        self.fileURLs = fileURLs
        self.promiseContentTypes = promiseContentTypes
        self.inlineImageTypes = inlineImageTypes
        self.webLinks = webLinks
        self.text = text
        self.suggestedFileName = suggestedFileName
    }
}

/// The representation to take from a drag.
public enum DropPlan: Equatable, Sendable {
    case files([URL])
    /// Receive file promises. `fallbackImageType` names inline image data to use if a single
    /// promise fails or stalls.
    case promises(count: Int, fallbackImageType: UTType?)
    case inlineImage(UTType)
    case webLinks([URL])
    case text(String)

    /// Inline formats in order of preference. Compressed originals beat TIFF, which sources
    /// usually add as a large, re-encoded copy.
    static let imagePreference: [UTType] = [.jpeg, .png, .gif, .webP, .heic, .heif, .bmp, .tiff]

    /// Chooses one representation, so a single drag never yields surprising duplicates.
    ///
    /// Order: files, then promises or inline image, then web links, then text. When a single
    /// promise and inline data share a content type, the inline bytes are the same file and arrive
    /// instantly, without depending on the source writing into our container, so they win. When the
    /// types differ (Photos promises a HEIC original but offers an inline TIFF preview), the
    /// promise wins and the inline image becomes its fallback.
    public static func choose(for snapshot: PasteboardSnapshot) -> DropPlan? {
        if !snapshot.fileURLs.isEmpty {
            return .files(snapshot.fileURLs)
        }

        // Only image promises can be matched with inline image data; a generic `public.data`
        // promise (Mail, for instance) must never be satisfied by an unrelated inline preview.
        let promisedTypes = (snapshot.promiseContentTypes.first ?? []).filter { $0.conforms(to: .image) }
        let bestInline = preferredImageType(in: snapshot.inlineImageTypes, matching: promisedTypes)

        if !snapshot.promiseContentTypes.isEmpty {
            if snapshot.promiseContentTypes.count == 1, let bestInline,
                promisedTypes.contains(where: { bestInline.conforms(to: $0) || $0.conforms(to: bestInline) })
            {
                return .inlineImage(bestInline)
            }
            let fallback = snapshot.promiseContentTypes.count == 1 ? bestInline : nil
            return .promises(count: snapshot.promiseContentTypes.count, fallbackImageType: fallback)
        }

        if let bestInline {
            return .inlineImage(bestInline)
        }
        if !snapshot.webLinks.isEmpty {
            return .webLinks(snapshot.webLinks)
        }
        if let text = snapshot.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(text)
        }
        return nil
    }

    /// Picks the inline image type that best matches the promised type, else the most preferred.
    static func preferredImageType(in offered: [UTType], matching promised: [UTType]) -> UTType? {
        let images = offered.filter { $0.conforms(to: .image) }
        if let match = images.first(where: { inline in
            promised.contains { inline.conforms(to: $0) || $0.conforms(to: inline) }
        }) {
            return match
        }
        for preferred in imagePreference {
            if let match = images.first(where: { $0.conforms(to: preferred) }) {
                return match
            }
        }
        return images.first
    }
}
