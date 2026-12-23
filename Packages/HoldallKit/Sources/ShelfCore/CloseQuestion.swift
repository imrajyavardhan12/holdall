import Foundation

/// What to ask when shelves can't close because some of their items can't be saved, and what is kept if the user closes
/// them anyway (ADR 0024). Pure: the app asks, and carries out the answer.
public struct CloseQuestion: Equatable, Sendable {
    /// How many items can't be saved, and on how many shelves.
    public let itemCount: Int
    public let shelfCount: Int
    /// How many of them Holdall has the only copy of, which cleanup deletes once no shelf holds it.
    public let onlyCopyCount: Int

    /// - Parameters:
    ///   - unsaved: The items that can't be saved, by shelf.
    ///   - exists: Whether a file of Holdall's own is still there.
    public init(unsaved: [[ShelfItem]], exists: (URL) -> Bool) {
        let items = unsaved.joined()
        itemCount = items.count
        shelfCount = unsaved.count
        onlyCopyCount = items.count { $0.origin == .materialized && exists($0.url) }
    }

    /// What stays of a shelf's `items` when the user lets go of `ids`. One that became ready to save while the question was
    /// on screen stays too.
    public static func kept(
        of items: [ShelfItem], lettingGoOf ids: Set<UUID>, known: [UUID: ItemBookmark]
    ) -> [ShelfItem] {
        items.filter { !ids.contains($0.id) || known[$0.id] != nil }
    }

    public var message: String {
        itemCount == 1 ? "Holdall can’t save 1 item." : "Holdall can’t save \(itemCount) items."
    }

    public var explanation: String {
        let isOne = itemCount == 1
        let consequence =
            "If you close \(shelfCount == 1 ? "the shelf" : "the shelves") anyway, Holdall forgets \(isOne ? "it" : "them") and keeps everything else."
        if onlyCopyCount == 0 {
            return "\(isOne ? "Its file" : "Their files") can’t be reached. \(consequence)"
        }
        let copies =
            isOne
            ? "Holdall has the only copy, which will be deleted. To keep it, drag it out first."
            : onlyCopyCount == 1
                ? "Holdall has the only copy of 1 of them, which will be deleted. To keep it, drag it out first."
                : "Holdall has the only copy of \(onlyCopyCount) of them, which will be deleted. To keep them, drag them out first."
        return "\(consequence) \(copies)"
    }
}
