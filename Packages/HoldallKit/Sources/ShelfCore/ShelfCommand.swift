import Foundation

/// Something another app asked Holdall to do: through a `holdall://` link (ADR 0016), and later the Services menu and
/// Shortcuts. Each command only adds or shows; none reads, removes or closes anything.
public enum ShelfCommand: Equatable, Sendable {
    /// Open an empty shelf where Settings says new shelves open.
    case newShelf
    /// Reopen the most recently closed shelf.
    case reopenLastShelf
    /// Show a pinned shelf, or bring it to the front.
    case showPinned(ShelfReference)
    /// Put content on the pinned shelf with this id, or on a new shelf when there is none. Only ever an id, never a
    /// name, which a page could guess (ADR 0016).
    case add(Content, toPinned: UUID?)

    /// What a command can put on a shelf: never files, which arrive only in ways that carry the user's consent.
    public enum Content: Equatable, Sendable {
        case text(String)
        case webLinks([URL])
    }

    /// The command's name for logs, without its content.
    public var name: String {
        switch self {
        case .newShelf: "new"
        case .reopenLastShelf: "reopen"
        case .showPinned: "show"
        case .add(.text, let shelf): shelf == nil ? "add text" : "add text to a pinned shelf"
        case .add(.webLinks(let urls), let shelf):
            "add \(urls.count) link(s)\(shelf == nil ? "" : " to a pinned shelf")"
        }
    }
}

/// Names a pinned shelf, by its identity, its name or both. Identity comes first: it survives a rename.
public struct ShelfReference: Equatable, Sendable {
    public let id: UUID?
    /// Tidied as shelf names are (`ShelfLabel`).
    public let name: String?

    public init(id: UUID? = nil, name: String? = nil) {
        self.id = id
        self.name = ShelfLabel.tidied(name)
    }

    /// The shelf among `shelves` (in the order they were pinned) this refers to: the one with its id, else the first
    /// whose name matches ignoring case. Names needn't be unique.
    public func match(in shelves: [(id: UUID, name: String?)]) -> UUID? {
        if let id, shelves.contains(where: { $0.id == id }) {
            return id
        }
        guard let name else { return nil }
        return shelves.first { shelf in
            shelf.name.map { $0.compare(name, options: .caseInsensitive) == .orderedSame } ?? false
        }?.id
    }
}
