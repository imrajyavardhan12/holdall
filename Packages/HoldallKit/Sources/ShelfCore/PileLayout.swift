import Foundation

/// Geometry of the item pile on a shelf: how each visible layer is turned, nudged, and faded.
///
/// Depth 0 is the front (most recently added) item. Layers behind it alternate left and right
/// with growing tilt, like photos dropped loosely on a table, so a pile reads as several items
/// at a glance. Only the first few are drawn; the rest would be hidden anyway.
public enum PileLayout {
    public static let maximumVisibleLayers = 4

    public struct Layer: Equatable, Sendable {
        /// Rotation in degrees. Positive is counterclockwise.
        public let angle: Double
        /// Vertical offset in points. Negative moves the layer down.
        public let yOffset: Double
        public let opacity: Double
    }

    /// Tilt per depth: front flat, then alternating sides, each a little steeper.
    static let angles: [Double] = [0, -7, 6, -11]
    static let yOffsets: [Double] = [0, -1.5, -2.5, -3.5]

    /// The items the pile shows, front first, of a shelf's items in the order they were added.
    public static func shownItems<Item>(of items: [Item]) -> [Item] {
        Array(items.suffix(maximumVisibleLayers).reversed())
    }

    /// The items whose content previews the pile keeps, front first: those it shows, and the one under them, which
    /// comes into view with its preview when the front item is removed.
    public static func previewedItems<Item>(of items: [Item]) -> [Item] {
        Array(items.suffix(maximumVisibleLayers + 1).reversed())
    }

    public static func layers(forItemCount count: Int) -> [Layer] {
        let visible = min(max(count, 0), maximumVisibleLayers)
        return (0..<visible).map { depth in
            Layer(angle: angles[depth], yOffset: yOffsets[depth], opacity: opacity(depth: depth))
        }
    }

    /// The front three layers are fully opaque. With deeper piles the last visible layer fades, hinting
    /// that more is underneath without adding clutter.
    static func opacity(depth: Int) -> Double {
        depth < 3 ? 1 : 0.65
    }
}
