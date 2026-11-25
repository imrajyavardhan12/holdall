import Foundation
import UniformTypeIdentifiers

/// Something to do with a shelf's items, from the command palette or an Actions menu (ADR 0021).
public enum ShelfAction: Hashable, Sendable {
    case open
    case quickLook
    case showInFinder
    case rename
    case removeFromShelf
    case copyPath
    case copyText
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
        [.open, .quickLook, .showInFinder, .copyPath, .copyText, .compress, .copy(to: .choose)]
            + savedFolders.map { .copy(to: .saved($0)) } + [.move(to: .choose)]
            + savedFolders.map { .move(to: .saved($0)) } + [.rename, .moveToTrash, .removeFromShelf]
    }

    /// The action's name; a saved folder's name comes from `folderName`.
    public func title(folderName: (UUID) -> String?) -> String {
        switch self {
        case .open: "Open"
        case .quickLook: "Quick Look"
        case .showInFinder: "Show in Finder"
        case .rename: "Rename"
        case .removeFromShelf: "Remove from Shelf"
        case .copyPath: "Copy Path"
        case .copyText: "Copy Text"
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
        case .removeFromShelf: ["delete", "clear"]
        case .copyPath: ["path", "location", "posix"]
        case .copyText: ["text", "contents", "url", "address", "clipboard"]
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

    public init(isOwned: Bool, isOnShelf: Bool, isText: Bool, isLink: Bool, isApp: Bool) {
        self.isOwned = isOwned
        self.isOnShelf = isOnShelf
        self.isText = isText
        self.isLink = isLink
        self.isApp = isApp
    }

    /// The facts its name gives.
    public init(url: URL, isOwned: Bool, isOnShelf: Bool) {
        let type = UTType(filenameExtension: url.pathExtension)
        self.init(
            isOwned: isOwned, isOnShelf: isOnShelf,
            isText: type?.conforms(to: .plainText) ?? false,
            isLink: ShelfItem.isLinkFile(url),
            isApp: type?.conforms(to: .application) ?? false)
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
        case .removeFromShelf, .moveToTrash:
            return subjects.allSatisfy(\.isOnShelf) ? .available(eligible: all, skipped: []) : .hidden
        case .copyText:
            let eligible = all.filter { subjects[$0].isText || subjects[$0].isLink }
            return eligible.isEmpty ? .hidden : .available(eligible: eligible, skipped: [])
        case .copy, .move:
            if case .move = action, !subjects.allSatisfy(\.isOnShelf) { return .hidden }
            let skipped = all.filter { subjects[$0].isApp }.map { Skipped(index: $0, reason: programReason) }
            guard skipped.count < subjects.count else { return .refused(programReason) }
            return .available(eligible: all.filter { !subjects[$0].isApp }, skipped: skipped)
        }
    }
}
