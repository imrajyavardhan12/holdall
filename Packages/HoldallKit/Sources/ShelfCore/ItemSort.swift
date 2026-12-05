import Foundation

/// How the item list orders a shelf's items (or a browsed folder's entries).
public enum ItemSort: String, CaseIterable, Codable, Sendable {
    /// Most recently added first, as the pile shows them.
    case added
    case name
    case kind
    case size

    public var title: String {
        switch self {
        case .added: "Date Added"
        case .name: "Name"
        case .kind: "Kind"
        case .size: "Size"
        }
    }

    /// Returns `entries` ordered by this sort without touching the disk.
    ///
    /// `.added` keeps the input order (newest first for shelf items, Finder order for browsed folders).
    /// `.size` puts larger items first and items whose size isn't known yet at the end, breaking ties by name.
    public func ordered<Entry>(
        _ entries: [Entry],
        name: (Entry) -> String,
        kind: (Entry) -> String,
        byteCount: (Entry) -> Int64?
    ) -> [Entry] {
        guard self != .added, entries.count > 1 else { return entries }
        switch self {
        case .added:
            return entries
        case .name:
            return entries.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        case .kind:
            return entries.sorted { lhs, rhs in
                let kindOrder = kind(lhs).localizedStandardCompare(kind(rhs))
                if kindOrder != .orderedSame { return kindOrder == .orderedAscending }
                return name(lhs).localizedStandardCompare(name(rhs)) == .orderedAscending
            }
        case .size:
            return entries.sorted { lhs, rhs in
                switch (byteCount(lhs), byteCount(rhs)) {
                case (let a?, let b?) where a != b:
                    return a > b
                case (.some, nil):
                    return true
                case (nil, .some):
                    return false
                default:
                    return name(lhs).localizedStandardCompare(name(rhs)) == .orderedAscending
                }
            }
        }
    }
}
