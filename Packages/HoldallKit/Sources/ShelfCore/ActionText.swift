import Foundation

/// What Copy Path and Copy Text put on the clipboard (ADR 0021).
public enum ActionText {
    /// Each item's path, one per line.
    public static func paths(of items: [URL]) -> String {
        items.map(\.path).joined(separator: "\n")
    }

    /// The most read from one text file: a clipboard is no place for a log file.
    public static let textLimit = 1_000_000

    /// The text of text items and the address of link items, separated by a blank line. Blocking: it reads the
    /// files. Items that are neither, or can't be read, are left out.
    public static func text(of items: [URL]) -> String {
        items.compactMap { item -> String? in
            if ShelfItem.isLinkFile(item) { return ShelfItem.linkAddress(of: item)?.absoluteString }
            guard let handle = try? FileHandle(forReadingFrom: item) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: textLimit), !data.isEmpty else { return nil }
            // Cut at the limit, the last character may be split: drop what doesn't decode at the end.
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFD}"))
        }
        .joined(separator: "\n\n")
    }
}

/// The line an action leaves in a shelf's footer: what was done, and what wasn't and why.
public struct ActionReport: Equatable, Sendable {
    public let message: String
    /// Some items weren't done.
    public let isPartial: Bool

    /// - Parameters:
    ///   - verb: what was done, as in "Moved" or "Copied".
    ///   - place: where to, as in "to the Trash", or empty.
    public init(verb: String, place: String = "", outcomes: [FileTransfer.Outcome]) {
        let done = outcomes.filter { if case .done = $0 { true } else { false } }.count
        let stopped = outcomes.contains(.stopped)
        let reasons: [String] = outcomes.compactMap {
            switch $0 {
            case .skipped(let reason), .failed(let reason): reason
            default: nil
            }
        }
        let placeSuffix = place.isEmpty ? "" : " " + place
        isPartial = done < outcomes.count
        guard isPartial else {
            message = "\(verb) \(Self.count(done))\(placeSuffix)"
            return
        }
        var parts = ["\(verb) \(done) of \(Self.count(outcomes.count))\(placeSuffix)"]
        if let common = Self.mostCommon(reasons) {
            let others = Set(reasons).count > 1 ? " (and other reasons)" : ""
            parts.append("\(reasons.count) not: \(common)\(others)")
        }
        if stopped { parts.append("Stopped") }
        message = parts.joined(separator: ". ")
    }

    private static func count(_ number: Int) -> String {
        number == 1 ? "1 item" : "\(number) items"
    }

    private static func mostCommon(_ reasons: [String]) -> String? {
        let counts = Dictionary(reasons.map { ($0, 1) }, uniquingKeysWith: +)
        // Ties go to the reason met first.
        return reasons.first { counts[$0] == counts.values.max() }
    }
}
