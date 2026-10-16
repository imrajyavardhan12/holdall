import CoreGraphics

/// Tells a click from the start of a drag, from where the mouse was pressed and released.
///
/// Closing the item list "on a click outside" must not react to a press that becomes a drag: dragging a
/// file from Finder onto the open list starts with a press in Finder.
public struct ClickRecognizer: Sendable {
    /// How far the pointer may travel between press and release and still be a click, in points.
    public static let tolerance: CGFloat = 4

    private var press: CGPoint?

    public init() {}

    public mutating func mouseDown(at point: CGPoint) {
        press = point
    }

    /// Whether the release ends a click. Each press counts once.
    public mutating func mouseUp(at point: CGPoint) -> Bool {
        defer { press = nil }
        guard let press else { return false }
        return hypot(point.x - press.x, point.y - press.y) <= Self.tolerance
    }

    public mutating func reset() {
        press = nil
    }
}
