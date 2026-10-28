import Foundation

/// The tints a shelf can have, so shelves can be told apart at a glance.
public enum ShelfColor: String, CaseIterable, Sendable {
    case red, orange, yellow, green, blue, purple, gray
}

/// What the user calls a shelf and how it is tinted. Both are optional: an unnamed shelf is captioned by its
/// items, an untinted one looks like any other.
public struct ShelfLabel: Codable, Equatable, Sendable {
    /// Longest name kept, in characters.
    public static let maximumNameLength = 60

    public let name: String?
    public var color: ShelfColor?

    public init(name: String? = nil, color: ShelfColor? = nil) {
        self.name = Self.tidied(name)
        self.color = color
    }

    public var isEmpty: Bool { name == nil && color == nil }

    /// How a shelf is listed (in the menu): by its name, or by what is on it.
    public func title(forItemsNamed names: [String]) -> String {
        if let name { return name }
        switch names.count {
        case 0: return "Empty Shelf"
        case 1: return names[0]
        default: return "\(names[0]) and \(names.count - 1) more"
        }
    }

    /// The same label with another name.
    public func renamed(_ name: String?) -> ShelfLabel {
        ShelfLabel(name: name, color: color)
    }

    /// `name` on one line, without surrounding spaces, cut to `maximumNameLength`; `nil` when nothing is left.
    static func tidied(_ name: String?) -> String? {
        guard let name else { return nil }
        let line = name.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maximumNameLength))
    }

    private enum CodingKeys: String, CodingKey {
        case name, color
    }

    /// A color this version doesn't know (saved by a later one) reads as none, rather than failing the whole file.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try container.decodeIfPresent(String.self, forKey: .name),
            color: try container.decodeIfPresent(String.self, forKey: .color).flatMap(ShelfColor.init(rawValue:)))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(color?.rawValue, forKey: .color)
    }
}
