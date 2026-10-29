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
    /// is on, or of the first display when it is on none.
    public static func centered(on point: CGPoint, size: CGSize, screens: [EdgeDock.Screen]) -> CGRect {
        let frame = CGRect(
            x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
        guard let screen = screens.first(where: { $0.frame.contains(point) }) ?? screens.first else { return frame }
        return clamped(frame, into: screen.visibleFrame)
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
        var frame = clamped(saved, into: screen.visibleFrame)
        func isTaken(_ frame: CGRect) -> Bool {
            occupied.contains { abs($0.x - frame.minX) < 2 && abs($0.y - frame.minY) < 2 }
        }
        while isTaken(frame) {
            let next = frame.offsetBy(dx: cascadeStep, dy: -cascadeStep)
            guard screen.visibleFrame.contains(next) else { break }
            frame = next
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
