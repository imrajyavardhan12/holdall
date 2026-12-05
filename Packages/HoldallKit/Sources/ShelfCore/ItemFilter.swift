import Foundation

/// Pure, zero-disk-I/O filtering for an expanded shelf's item list (⌘F).
///
/// Splits the query on whitespace and keeps every item whose name contains every term (case- and diacritic-insensitive),
/// preserving the caller's active sort order.
public enum ItemFilter {
    /// Non-empty search terms extracted from `query`.
    public static func terms(for query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Whether `query` actively narrows the list.
    public static func isActive(_ query: String) -> Bool {
        !terms(for: query).isEmpty
    }

    /// Returns items matching every whitespace-separated term in `query`, preserving input order.
    public static func filter<T>(_ items: [T], query: String, name: (T) -> String) -> [T] {
        let terms = terms(for: query)
        guard !terms.isEmpty else { return items }
        return items.filter { item in
            let candidate = name(item)
            return terms.allSatisfy { term in
                candidate.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }
}
