import CoreGraphics
import Foundation

/// Where a new shelf opens, as chosen in Settings (ADR 0013). A shelf opened by a drag (a shake, a held key) always
/// opens under the pointer, so the drop lands on it.
public enum NewShelfLocation: String, CaseIterable, Sendable {
    case pointer
    case lastPlace
}

/// Where a new shelf's frame goes, on the displays there are now.
public enum NewShelfPlacement {
    /// Centred on `point`, kept inside the visible part (clear of the menu bar and the Dock) of the display the point
    /// is on, or of the first display when it is on none. A shelf already there steps the new one aside, as at the
    /// last place, as far as the display allows: two drops onto the notch open two shelves at the same point.
    public static func centered(
        on point: CGPoint, size: CGSize, screens: [EdgeDock.Screen], occupied: [CGPoint] = []
    ) -> CGRect {
        let (frame, visible) = placed(on: point, size: size, screens: screens)
        return steppedAside(frame, within: visible, from: occupied)
    }

    /// For a shelf a drag opened (a shake, a held key): centred on the pointer as `centered`, but it steps aside only
    /// while it stays under the pointer, so the drop lands on it. Pulled on screen from over the Dock or the menu bar,
    /// it isn't under the pointer to begin with, and steps aside as any other.
    public static func underPointer(
        _ point: CGPoint, size: CGSize, screens: [EdgeDock.Screen], occupied: [CGPoint]
    ) -> CGRect {
        let (frame, visible) = placed(on: point, size: size, screens: screens)
        return steppedAside(frame, within: visible, from: occupied, keeping: frame.contains(point) ? point : nil)
    }

    /// Centred on `point`, kept inside the visible part of its display; and that visible part.
    private static func placed(
        on point: CGPoint, size: CGSize, screens: [EdgeDock.Screen]
    ) -> (frame: CGRect, visible: CGRect) {
        let frame = CGRect(
            x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
        guard let screen = screens.first(where: { $0.frame.contains(point) }) ?? screens.first else {
            return (frame, frame)
        }
        return (clamped(frame, into: screen.visibleFrame), screen.visibleFrame)
    }

    /// At `origin`, where the user last left a shelf, pulled fully into the visible part (clear of the menu bar and
    /// the Dock) of the display its centre is on; `nil` when no display shows that place any more. A shelf already
    /// there (an origin in `occupied`) moves the new one 24 points down and to the right, as often as needed while it
    /// stays on that display.
    public static func atLastPlace(
        _ origin: CGPoint, size: CGSize, screens: [EdgeDock.Screen], occupied: [CGPoint]
    ) -> CGRect? {
        let saved = CGRect(origin: origin, size: size)
        guard let screen = screens.first(where: { $0.frame.contains(CGPoint(x: saved.midX, y: saved.midY)) })
        else { return nil }
        return steppedAside(clamped(saved, into: screen.visibleFrame), within: screen.visibleFrame, from: occupied)
    }

    /// `frame`, or, while a shelf is there already (an origin in `occupied`), the nearest free spot along the
    /// diagonals, 24 points a step: down and to the right first, as windows cascade, then up and to the right, down and
    /// to the left, up and to the left. A spot must be inside `visible`, and over `point` when one is given. With no
    /// free spot anywhere, `frame` itself.
    private static func steppedAside(
        _ frame: CGRect, within visible: CGRect, from occupied: [CGPoint], keeping point: CGPoint? = nil
    ) -> CGRect {
        func isTaken(_ frame: CGRect) -> Bool {
            occupied.contains { abs($0.x - frame.minX) < 2 && abs($0.y - frame.minY) < 2 }
        }
        func fits(_ frame: CGRect) -> Bool {
            visible.contains(frame) && (point.map(frame.contains) ?? true)
        }
        guard isTaken(frame) else { return frame }
        let directions = [
            CGVector(dx: 1, dy: -1), CGVector(dx: 1, dy: 1), CGVector(dx: -1, dy: -1), CGVector(dx: -1, dy: 1),
        ]
        for direction in directions {
            var step = 1
            while true {
                let candidate = frame.offsetBy(
                    dx: direction.dx * cascadeStep * CGFloat(step), dy: direction.dy * cascadeStep * CGFloat(step))
                // Beyond the display (or off the point), this diagonal has no more spots.
                guard fits(candidate) else { break }
                if !isTaken(candidate) { return candidate }
                step += 1
            }
        }
        return frame
    }

    static let cascadeStep: CGFloat = 24

    private static func clamped(_ frame: CGRect, into visible: CGRect) -> CGRect {
        var frame = frame
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        return frame
    }
}

/// Where the user last left a shelf (its origin with the item list closed), saved for `NewShelfLocation.lastPlace`.
///
/// Saved as `{"version": 1, "x": …, "y": …}`. Every move replaces it, and it holds nothing the user would miss, so a
/// value that can't be read is simply no place: the shelf opens under the pointer until the next move.
public struct LastShelfPlace: Equatable, Sendable {
    public var origin: CGPoint

    public init(origin: CGPoint) {
        self.origin = origin
    }

    private struct Stored: Codable {
        var version: Int
        var x: Double
        var y: Double
    }

    private static let formatVersion = 1

    public init?(data: Data) {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == Self.formatVersion
        else { return nil }
        origin = CGPoint(x: stored.x, y: stored.y)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Stored(version: Self.formatVersion, x: origin.x, y: origin.y))
    }
}
