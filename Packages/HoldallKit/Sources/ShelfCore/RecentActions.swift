import Foundation

/// Persists the actions run most recently across launches, so the command palette ranks familiar actions first among
/// equal matches. Uses a versioned JSON format and preserves unknown tokens from newer versions without failing.
public struct RecentActions: Equatable, Sendable {
    public static let limit = 20
    public static let formatVersion = 1

    public enum LoadError: Error, Equatable {
        case unsupportedVersion(Int)
    }

    /// Known actions, most recent first.
    public private(set) var actions: [ShelfAction]
    /// Raw storage tokens kept in order, so unknown actions saved by a newer version survive a write-back.
    private var tokens: [String]

    public init(actions: [ShelfAction] = []) {
        let trimmed = Array(actions.prefix(Self.limit))
        self.actions = trimmed
        self.tokens = trimmed.map(\.storageKey)
    }

    /// Records `action` as the most recently used, deduplicating any earlier occurrence.
    public mutating func record(_ action: ShelfAction) {
        let key = action.storageKey
        tokens = [key] + tokens.filter { $0 != key }.prefix(Self.limit - 1)
        actions = tokens.compactMap(ShelfAction.init(storageKey:))
    }

    private struct Envelope: Codable {
        var version: Int
        var actions: [String]
    }

    public init(data: Data) throws {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.version == Self.formatVersion else {
            throw LoadError.unsupportedVersion(envelope.version)
        }
        var seen: Set<String> = []
        let deduped = envelope.actions.filter { seen.insert($0).inserted }
        tokens = Array(deduped.prefix(Self.limit))
        actions = tokens.compactMap(ShelfAction.init(storageKey:))
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Envelope(version: Self.formatVersion, actions: tokens))
    }
}
