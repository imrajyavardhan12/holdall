import Foundation
import UniformTypeIdentifiers

/// Something to do with a shelf's items, from the command palette or an Actions menu (ADR 0021).
public enum ShelfAction: Hashable, Sendable {
    case open
    case quickLook
    case showInFinder
    case rename
    case batchRename
    case moveToNewShelf
    case removeFromShelf
    case copyPath
    case copyText
    case extractText
    case stripMetadata
    case resizeImage(ImageResizePreset)
    case compressImage
    case convertImage(ImageFormat)
    case imagesToPDF
    case mergePDFs
    case protectPDF
    case compress
    case moveToTrash
    case copy(to: Destination)
    case move(to: Destination)

    /// Where a copy or move goes: a folder chosen now, in an open panel, or one chosen before (`SavedFolderStore`).
    public enum Destination: Hashable, Sendable {
        case choose
        case saved(UUID)
    }

    /// The actions offered, in the order they're listed before anything is typed. Saved folders come after the
    /// "choose" ones, most recently used first, as `savedFolders` lists them.
    public static func catalog(savedFolders: [UUID] = []) -> [ShelfAction] {
        [.open, .quickLook, .showInFinder, .copyPath, .copyText, .compress]
            + [.extractText, .stripMetadata, .compressImage]
            + ImageResizePreset.allCases.map { .resizeImage($0) }
            + ImageFormat.allCases.map { .convertImage($0) }
            + [.imagesToPDF, .mergePDFs, .protectPDF, .copy(to: .choose)]
            + savedFolders.map { .copy(to: .saved($0)) } + [.move(to: .choose)]
            + savedFolders.map { .move(to: .saved($0)) }
            + [.rename, .batchRename, .moveToNewShelf, .moveToTrash, .removeFromShelf]
    }

    /// The action's name; a saved folder's name comes from `folderName`.
    public func title(folderName: (UUID) -> String?) -> String {
        switch self {
        case .open: "Open"
        case .quickLook: "Quick Look"
        case .showInFinder: "Show in Finder"
        case .rename: "Rename"
        case .batchRename: "Batch Rename…"
        case .moveToNewShelf: "Move to New Shelf"
        case .removeFromShelf: "Remove from Shelf"
        case .copyPath: "Copy Path"
        case .copyText: "Copy Text"
        case .extractText: "Extract Text (OCR)"
        case .stripMetadata: "Strip Metadata"
        case .resizeImage(let preset): preset.title
        case .compressImage: "Shrink Image (JPEG)"
        case .convertImage(let format): "Convert to \(format.title)"
        case .imagesToPDF: "Images to PDF"
        case .mergePDFs: "Merge PDFs"
        case .protectPDF: "Password-Protect PDF"
        case .compress: "Compress"
        case .moveToTrash: "Move to Trash"
        case .copy(to: .choose): "Copy to Folder…"
        case .move(to: .choose): "Move to Folder…"
        case .copy(to: .saved(let id)): "Copy to “\(folderName(id) ?? "Folder")”"
        case .move(to: .saved(let id)): "Move to “\(folderName(id) ?? "Folder")”"
        }
    }

    /// Other words the palette finds it by.
    public var keywords: [String] {
        switch self {
        case .open: ["launch"]
        case .quickLook: ["preview", "look"]
        case .showInFinder: ["reveal", "finder", "locate"]
        case .rename: ["name"]
        case .batchRename: ["rename", "bulk", "multiple", "replace", "prefix", "suffix", "number", "sequence"]
        case .moveToNewShelf: ["split", "shelf", "separate", "new"]
        case .removeFromShelf: ["delete", "clear"]
        case .copyPath: ["path", "location", "posix"]
        case .copyText: ["text", "contents", "url", "address", "clipboard"]
        case .extractText: ["ocr", "recognize", "scan", "text", "image", "clipboard"]
        case .stripMetadata: ["exif", "gps", "privacy", "clean", "metadata", "image"]
        case .resizeImage(let preset): preset.keywords
        case .compressImage: ["optimize", "smaller", "shrink", "reduce", "web", "jpeg", "jpg", "image"]
        case .convertImage(let format): ["image", "format", "export", format.rawValue, format.fileExtension]
        case .imagesToPDF: ["pdf", "image", "combine", "document"]
        case .mergePDFs: ["pdf", "combine", "join", "merge"]
        case .protectPDF: ["pdf", "password", "lock", "encrypt", "protect", "secure"]
        case .compress: ["zip", "archive"]
        case .moveToTrash: ["delete", "bin", "trash"]
        case .copy: ["duplicate", "folder", "save"]
        case .move: ["folder", "file"]
        }
    }

    /// Whether running it changes files on disk (and so may be refused for an item when it runs).
    public var changesFiles: Bool {
        switch self {
        case .moveToTrash, .copy, .move: true
        default: false
        }
    }

    /// SF Symbol shown beside the action in the command palette.
    public var symbolName: String {
        switch self {
        case .open: "arrow.up.forward.square"
        case .quickLook: "eye"
        case .showInFinder: "folder"
        case .rename: "pencil"
        case .batchRename: "pencil.and.list.clipboard"
        case .moveToNewShelf: "rectangle.badge.plus"
        case .removeFromShelf: "minus.circle"
        case .copyPath: "doc.on.clipboard"
        case .copyText: "text.alignleft"
        case .extractText: "text.viewfinder"
        case .stripMetadata: "eye.slash"
        case .resizeImage: "arrow.down.right.and.arrow.up.left"
        case .compressImage: "arrow.down.circle"
        case .convertImage: "arrow.triangle.2.circlepath"
        case .imagesToPDF: "doc.richtext"
        case .mergePDFs: "doc.on.doc.fill"
        case .protectPDF: "lock.doc"
        case .compress: "archivebox"
        case .moveToTrash: "trash"
        case .copy: "doc.on.doc"
        case .move: "arrow.right.circle"
        }
    }

    /// Shortcut hint shown on the right of the action in the command palette, when the item list has one for it.
    public var shortcutHint: String? {
        switch self {
        case .open: "⌘O"
        case .quickLook: "Space"
        case .showInFinder: "⌘R"
        case .rename: "↩"
        case .removeFromShelf: "⌫"
        default: nil
        }
    }

    /// Stable string token for persisting recent actions across launches.
    public var storageKey: String {
        switch self {
        case .open: "open"
        case .quickLook: "quickLook"
        case .showInFinder: "showInFinder"
        case .rename: "rename"
        case .batchRename: "batchRename"
        case .moveToNewShelf: "moveToNewShelf"
        case .removeFromShelf: "removeFromShelf"
        case .copyPath: "copyPath"
        case .copyText: "copyText"
        case .extractText: "extractText"
        case .stripMetadata: "stripMetadata"
        case .resizeImage(let preset): "resizeImage:\(preset.rawValue)"
        case .compressImage: "compressImage"
        case .convertImage(let format): "convertImage:\(format.rawValue)"
        case .imagesToPDF: "imagesToPDF"
        case .mergePDFs: "mergePDFs"
        case .protectPDF: "protectPDF"
        case .compress: "compress"
        case .moveToTrash: "moveToTrash"
        case .copy(to: .choose): "copy:choose"
        case .move(to: .choose): "move:choose"
        case .copy(to: .saved(let id)): "copy:\(id.uuidString)"
        case .move(to: .saved(let id)): "move:\(id.uuidString)"
        }
    }

    /// Decodes a `storageKey`, returning `nil` for unknown actions from another version.
    public init?(storageKey: String) {
        switch storageKey {
        case "open": self = .open
        case "quickLook": self = .quickLook
        case "showInFinder": self = .showInFinder
        case "rename": self = .rename
        case "batchRename": self = .batchRename
        case "moveToNewShelf": self = .moveToNewShelf
        case "removeFromShelf": self = .removeFromShelf
        case "copyPath": self = .copyPath
        case "copyText": self = .copyText
        case "extractText": self = .extractText
        case "stripMetadata": self = .stripMetadata
        case "compressImage": self = .compressImage
        case "imagesToPDF": self = .imagesToPDF
        case "mergePDFs": self = .mergePDFs
        case "protectPDF": self = .protectPDF
        case "compress": self = .compress
        case "moveToTrash": self = .moveToTrash
        case "copy:choose": self = .copy(to: .choose)
        case "move:choose": self = .move(to: .choose)
        default:
            if storageKey.hasPrefix("copy:"), let id = UUID(uuidString: String(storageKey.dropFirst(5))) {
                self = .copy(to: .saved(id))
            } else if storageKey.hasPrefix("move:"), let id = UUID(uuidString: String(storageKey.dropFirst(5))) {
                self = .move(to: .saved(id))
            } else if storageKey.hasPrefix("resizeImage:"),
                let preset = ImageResizePreset(rawValue: String(storageKey.dropFirst(12)))
            {
                self = .resizeImage(preset)
            } else if storageKey.hasPrefix("convertImage:"),
                let format = ImageFormat(rawValue: String(storageKey.dropFirst(13)))
            {
                self = .convertImage(format)
            } else {
                return nil
            }
        }
    }
}

/// What an action needs to know about an item to decide whether it applies, without asking the disk.
public struct ActionSubject: Equatable, Sendable {
    /// A file Holdall made (`ShelfItem.Origin.materialized`).
    public var isOwned: Bool
    /// On the shelf itself, rather than inside a folder opened from it.
    public var isOnShelf: Bool
    /// Plain text, by its name.
    public var isText: Bool
    /// A link file (`.webloc`, `.inetloc`).
    public var isLink: Bool
    /// An app, by its name.
    public var isApp: Bool
    /// An image file, by its name.
    public var isImage: Bool
    /// A PDF document, by its name.
    public var isPDF: Bool
    /// Lowercased path extension (for format checks like avoiding redundant image conversion).
    public var pathExtension: String

    public init(
        isOwned: Bool, isOnShelf: Bool, isText: Bool, isLink: Bool, isApp: Bool,
        isImage: Bool = false, isPDF: Bool = false, pathExtension: String = ""
    ) {
        self.isOwned = isOwned
        self.isOnShelf = isOnShelf
        self.isText = isText
        self.isLink = isLink
        self.isApp = isApp
        self.isImage = isImage
        self.isPDF = isPDF
        self.pathExtension = pathExtension.lowercased()
    }

    /// The facts its name gives.
    public init(url: URL, isOwned: Bool, isOnShelf: Bool) {
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        self.init(
            isOwned: isOwned, isOnShelf: isOnShelf,
            isText: type?.conforms(to: .plainText) ?? false,
            isLink: ShelfItem.isLinkFile(url),
            isApp: type?.conforms(to: .application) ?? false,
            isImage: type?.conforms(to: .image) ?? false,
            isPDF: type?.conforms(to: .pdf) ?? false,
            pathExtension: ext)
    }
}

/// Whether an action is offered for some items, and for which of them.
public enum ActionAvailability: Equatable, Sendable {
    /// Not offered: it doesn't apply to these items.
    case hidden
    /// Offered dimmed: it applies, but every item is refused, for this reason.
    case refused(String)
    /// Offered, for the items at these positions. Others are skipped, each with a reason.
    case available(eligible: [Int], skipped: [Skipped])

    public struct Skipped: Equatable, Sendable {
        public let index: Int
        public let reason: String
    }

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    /// Why a program isn't copied or moved (ADR 0021).
    public static let programReason =
        "Apps and tools are copied and moved in Finder: Holdall's copy would be stopped by Gatekeeper"
    public static let renameReason = "Only items Holdall created can be renamed"

    /// Whether `action` is offered for `subjects`.
    public static func of(_ action: ShelfAction, for subjects: [ActionSubject]) -> ActionAvailability {
        guard !subjects.isEmpty else { return .hidden }
        let all = Array(subjects.indices)
        switch action {
        case .open, .quickLook, .showInFinder, .copyPath, .compress:
            return .available(eligible: all, skipped: [])
        case .rename:
            guard subjects.count == 1, subjects[0].isOnShelf else { return .hidden }
            return subjects[0].isOwned ? .available(eligible: all, skipped: []) : .refused(renameReason)
        case .batchRename:
            guard subjects.count >= 2, subjects.allSatisfy(\.isOnShelf) else { return .hidden }
            let eligible = all.filter { subjects[$0].isOwned }
            guard !eligible.isEmpty else { return .refused(renameReason) }
            let skipped = all.filter { !subjects[$0].isOwned }.map { Skipped(index: $0, reason: renameReason) }
            return .available(eligible: eligible, skipped: skipped)
        case .moveToNewShelf, .removeFromShelf, .moveToTrash:
            return subjects.allSatisfy(\.isOnShelf) ? .available(eligible: all, skipped: []) : .hidden
        case .copyText:
            let eligible = all.filter { subjects[$0].isText || subjects[$0].isLink }
            return eligible.isEmpty ? .hidden : .available(eligible: eligible, skipped: [])
        case .extractText, .stripMetadata, .resizeImage, .compressImage, .imagesToPDF:
            let eligible = all.filter { subjects[$0].isImage }
            return eligible.isEmpty ? .hidden : .available(eligible: eligible, skipped: [])
        case .convertImage(let format):
            let images = all.filter { subjects[$0].isImage }
            guard !images.isEmpty else { return .hidden }
            let eligible = images.filter { !format.matchingExtensions.contains(subjects[$0].pathExtension) }
            return eligible.isEmpty ? .hidden : .available(eligible: eligible, skipped: [])
        case .mergePDFs:
            let eligible = all.filter { subjects[$0].isPDF }
            return eligible.count >= 2 ? .available(eligible: eligible, skipped: []) : .hidden
        case .protectPDF:
            let eligible = all.filter { subjects[$0].isPDF }
            return eligible.isEmpty ? .hidden : .available(eligible: eligible, skipped: [])
        case .copy, .move:
            if case .move = action, !subjects.allSatisfy(\.isOnShelf) { return .hidden }
            let skipped = all.filter { subjects[$0].isApp }.map { Skipped(index: $0, reason: programReason) }
            guard skipped.count < subjects.count else { return .refused(programReason) }
            return .available(eligible: all.filter { !subjects[$0].isApp }, skipped: skipped)
        }
    }
}
