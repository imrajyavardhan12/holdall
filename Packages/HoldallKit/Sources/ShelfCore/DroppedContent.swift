import AppKit
import UniformTypeIdentifiers

/// Image bytes carried directly on a pasteboard.
public struct InlineImage: Sendable {
    public let data: Data
    public let type: UTType
    /// File name suggested by the source, when it offered one.
    public let suggestedName: String?

    public init(data: Data, type: UTType, suggestedName: String?) {
        self.data = data
        self.type = type
        self.suggestedName = suggestedName
    }
}

/// The content of a drag or paste, decoded from a pasteboard according to ``DropPlan``.
public enum DroppedContent {
    case files([URL])
    /// What is in files that won't last where they are. Never on a drag: the share extension sends it (`SharedFile`).
    case copies([SharedFile])
    /// File promises to receive. `fallback` is used if a single promise fails or stalls.
    case promises([NSFilePromiseReceiver], fallback: InlineImage?)
    case image(InlineImage)
    case webLinks([URL])
    case text(String)

    /// Type a promise source uses to suggest the delivered file's name.
    static let suggestedFileNameType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-suggested-file-name")
    /// HTML for a dragged picture: Chromium browsers offer the `<img>` tag alone, others the selection's HTML.
    static let imageHTMLTypes = [NSPasteboard.PasteboardType("org.chromium.image-html"), .html]

    /// Pasteboard types a shelf should register for to receive everything decodable here.
    public static let acceptedTypes: [NSPasteboard.PasteboardType] =
        [.fileURL, .URL, .string]
        + DropPlan.imagePreference.map { NSPasteboard.PasteboardType($0.identifier) }
        + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// The operation a drop onto Holdall (a shelf, the notch) asks for, given what the drag's source allows: a copy
    /// when it can, never a move, so a drop never takes a file away from where it was.
    public static func dropOperation(allowedBySource mask: NSDragOperation) -> NSDragOperation {
        if mask.contains(.copy) { return .copy }
        if mask.contains(.generic) { return .generic }
        if mask.contains(.link) { return .link }
        return []
    }

    /// Decodes the pasteboard, or returns `nil` when it holds nothing a shelf can keep.
    /// `includingPromises`: false for a service's pasteboard, where nothing would answer a promise; what else it
    /// holds is read instead.
    public static func read(from pasteboard: NSPasteboard, includingPromises: Bool = true) -> DroppedContent? {
        let receivers =
            includingPromises
            ? pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? [] : []
        let snapshot = snapshot(of: pasteboard, promises: receivers)

        switch DropPlan.choose(for: snapshot) {
        case .files(let urls):
            return .files(urls)
        case .promises(_, let fallbackType):
            let fallback = fallbackType.flatMap { inlineImage(of: $0, from: pasteboard, snapshot: snapshot) }
            return .promises(receivers, fallback: fallback)
        case .inlineImage(let type):
            return inlineImage(of: type, from: pasteboard, snapshot: snapshot).map(DroppedContent.image)
        case .webLinks(let urls):
            return .webLinks(urls)
        case .text(let text):
            return .text(text)
        case nil:
            return nil
        }
    }

    /// Reads the facts ``DropPlan`` needs. Image bytes are not loaded here, only their types.
    public static func snapshot(
        of pasteboard: NSPasteboard,
        promises: [NSFilePromiseReceiver]? = nil
    ) -> PasteboardSnapshot {
        let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL] ?? []
        let receivers =
            promises ?? pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]
            ?? []
        let allURLs = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []

        return PasteboardSnapshot(
            fileURLs: fileURLs,
            promiseContentTypes: receivers.map { $0.fileTypes.compactMap(UTType.init) },
            inlineImageTypes: (pasteboard.types ?? []).compactMap { UTType($0.rawValue) }.filter {
                $0.conforms(to: .image)
            },
            webLinks: allURLs.filter { ["http", "https"].contains($0.scheme?.lowercased()) },
            text: pasteboard.string(forType: .string),
            suggestedFileName: pasteboard.string(forType: suggestedFileNameType)
        )
    }

    private static func inlineImage(of type: UTType, from pasteboard: NSPasteboard, snapshot: PasteboardSnapshot)
        -> InlineImage?
    {
        guard let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)), !data.isEmpty else {
            return nil
        }
        let html = imageHTMLTypes.lazy.compactMap { pasteboard.string(forType: $0) }.first
        let name = ImageNaming.suggestedName(
            promisedName: snapshot.suggestedFileName, imageHTML: html, pageURL: snapshot.webLinks.first)
        return InlineImage(data: data, type: type, suggestedName: name)
    }
}
