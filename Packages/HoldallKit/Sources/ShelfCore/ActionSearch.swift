import Foundation

/// Orders a palette's choices by how well they match what was typed (ADR 0021).
public enum ActionSearch {
    /// A choice as the palette shows it.
    public struct Candidate<ID: Hashable & Sendable>: Sendable {
        public let id: ID
        public let title: String
        public let keywords: [String]

        public init(id: ID, title: String, keywords: [String] = []) {
            self.id = id
            self.title = title
            self.keywords = keywords
        }
    }

    /// The candidates that match `query`, best first. Nothing typed keeps them in their order. Equal matches go by
    /// `recent` (most recent first), then by their order.
    public static func rank<ID>(_ query: String, _ candidates: [Candidate<ID>], recent: [ID] = []) -> [ID] {
        let typed = fold(query).trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return candidates.map(\.id) }
        let recency = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return candidates.enumerated()
            .compactMap { offset, candidate in
                score(typed, candidate).map { (candidate.id, $0, recency[candidate.id] ?? Int.max, offset) }
            }
            .sorted { ($0.1, $0.2, $0.3) < ($1.1, $1.2, $1.3) }
            .map(\.0)
    }

    /// Lower is better; `nil` doesn't match.
    static func score<ID>(_ typed: String, _ candidate: Candidate<ID>) -> Int? {
        let title = fold(candidate.title)
        if title.hasPrefix(typed) { return 0 }
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if words.contains(where: { $0.hasPrefix(typed) }) { return 1 }
        if initials(of: words).hasPrefix(typed) { return 2 }
        if candidate.keywords.contains(where: { fold($0).hasPrefix(typed) }) { return 3 }
        if isSubsequence(typed, of: title) { return 4 }
        return nil
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func initials(of words: [String]) -> String {
        String(words.compactMap(\.first))
    }

    private static func isSubsequence(_ typed: String, of title: String) -> Bool {
        var rest = Substring(title)
        for character in typed where character != " " {
            guard let found = rest.firstIndex(of: character) else { return false }
            rest = rest[rest.index(after: found)...]
        }
        return true
    }
}
