import CoreGraphics

/// Where a shelf goes when the user lets go of it, and where a docked shelf sits (ADR 0009).
///
/// A shelf moved more than `dockingOverhang` of its width past the left or right edge of a display, or thrown
/// toward that edge once past it, docks there: it tucks in, leaving `visibleFraction` of its width showing, and
/// slides out while the user works with it. Only edges with no display beyond them dock, so a shelf can still be
/// moved from one display to another. A shelf left partly off every display is pulled back onto the one it is
/// mostly on. All frames are in screen coordinates (origin at the bottom left of the main display).
public enum EdgeDock {
    public enum Edge: String, Sendable {
        case left, right
    }

    /// A display.
    public struct Screen: Equatable, Sendable {
        public var frame: CGRect
        /// The part not taken by the menu bar or the Dock.
        public var visibleFrame: CGRect

        public init(frame: CGRect, visibleFrame: CGRect) {
            self.frame = frame
            self.visibleFrame = visibleFrame
        }
    }

    public enum Placement: Equatable, Sendable {
        /// Leave the shelf where it is.
        case stay
        /// Move the shelf to this frame, on a display, undocked.
        case moveOnScreen(CGRect)
        /// Dock the shelf to this edge, at this frame: tucked in (slid out only from `rearranged`).
        case dock(Edge, CGRect)
    }

    /// How much of a docked shelf's width shows.
    public static let visibleFraction: CGFloat = 0.16
    /// How much of its width a shelf released without a throw must be past an edge to dock.
    public static let dockingOverhang: CGFloat = 0.4
    /// How fast, in points per second, a shelf already past an edge must be moving toward it to dock.
    public static let flingSpeed: CGFloat = 300
    /// How far, in points, a docked shelf moved along its edge may be let go of from it and stay docked.
    public static let edgeTolerance: CGFloat = 8

    /// What to do with a shelf the user has just let go of, moving `velocityX` points per second. A shelf
    /// `dockedTo` an edge, slid out and moved along it, stays docked if let go of against that edge. Without
    /// `allowsDocking` (a shelf showing its item list), it is only pulled back on screen.
    public static func placement(
        forReleased frame: CGRect, velocityX: CGFloat, screens: [Screen], dockedTo: Edge? = nil,
        allowsDocking: Bool = true
    ) -> Placement {
        guard let screen = screen(for: frame, screens: screens) else { return .stay }
        if allowsDocking, let dockedTo, isOuter(dockedTo, of: screen, alongside: frame, screens: screens) {
            let visible = screen.visibleFrame
            let gap = dockedTo == .left ? frame.minX - visible.minX : visible.maxX - frame.maxX
            if gap <= edgeTolerance {
                return .dock(dockedTo, dockedFrame(frame, at: dockedTo, on: screen))
            }
        }
        if allowsDocking, let (edge, fraction) = overhang(of: frame, on: screen, screens: screens) {
            let towardEdge = edge == .left ? -velocityX : velocityX
            if fraction >= dockingOverhang || (fraction > 0 && towardEdge >= flingSpeed) {
                return .dock(edge, dockedFrame(frame, at: edge, on: screen))
            }
        }
        if isOnScreen(frame, screens: screens) { return .stay }
        return .moveOnScreen(clamped(frame, into: screen.visibleFrame))
    }

    /// The edge a shelf being moved would dock to if let go of now without a throw, or `nil`: what `placement`
    /// does, shown while dragging.
    public static func dockingEdge(
        for frame: CGRect, screens: [Screen], dockedTo: Edge? = nil, allowsDocking: Bool = true
    ) -> Edge? {
        let placement = placement(
            forReleased: frame, velocityX: 0, screens: screens, dockedTo: dockedTo, allowsDocking: allowsDocking)
        guard case .dock(let edge, _) = placement else { return nil }
        return edge
    }

    /// What to do with a shelf let go of with Command held: leave it exactly there, unless less of it shows than of
    /// a docked shelf, which would leave it lost off screen.
    public static func freePlacement(for frame: CGRect, screens: [Screen]) -> Placement {
        let shown = screens.reduce(0) { $0 + area($1.visibleFrame.intersection(frame)) }
        guard shown < area(frame) * visibleFraction - 0.5, let screen = screen(for: frame, screens: screens) else {
            return .stay
        }
        return .moveOnScreen(clamped(frame, into: screen.visibleFrame))
    }

    /// Where a shelf goes after displays were added, removed or rearranged, or the Dock moved. A docked shelf
    /// keeps its edge (`redocked`), slid out if it was; with no display at all for a moment it stays as it is.
    /// An undocked shelf stays wherever it still shows (`freePlacement`).
    public static func rearranged(_ frame: CGRect, dockedTo edge: Edge?, slidOut: Bool, screens: [Screen])
        -> Placement
    {
        guard let edge else { return freePlacement(for: frame, screens: screens) }
        let placement = redocked(frame, at: edge, screens: screens)
        guard slidOut, case .dock(_, let docked) = placement,
            let screen = screen(forDocked: docked, at: edge, screens: screens)
        else { return placement }
        return .dock(edge, revealedFrame(docked, at: edge, on: screen))
    }

    /// A docked shelf slid out, fully on screen against its edge.
    public static func revealedFrame(_ frame: CGRect, at edge: Edge, on screen: Screen) -> CGRect {
        let visible = screen.visibleFrame
        var revealed = clamped(frame, into: visible)
        revealed.origin.x = edge == .left ? visible.minX : visible.maxX - frame.width
        return revealed
    }

    /// The display a docked shelf is on: the one its strip shows on, or the nearest when that one is gone.
    public static func screen(forDocked frame: CGRect, at edge: Edge, screens: [Screen]) -> Screen? {
        let width = frame.width * visibleFraction
        let strip = CGRect(
            x: edge == .left ? frame.maxX - width : frame.minX, y: frame.minY, width: width, height: frame.height)
        return screen(for: strip, screens: screens)
    }

    /// Where a docked shelf goes after displays were added, removed or rearranged: docked to the same edge of
    /// the display it is on, or slid out onto it when another display now lies beyond that edge.
    public static func redocked(_ frame: CGRect, at edge: Edge, screens: [Screen]) -> Placement {
        guard let screen = screen(forDocked: frame, at: edge, screens: screens) else { return .stay }
        guard isOuter(edge, of: screen, alongside: frame, screens: screens) else {
            return .moveOnScreen(revealedFrame(frame, at: edge, on: screen))
        }
        return .dock(edge, dockedFrame(frame, at: edge, on: screen))
    }

    /// Docks an undocked (or already docked) `frame` toward `edge` of the display it mostly sits on, if that edge is
    /// an outer edge with no display beyond it; returns `.stay` otherwise.
    public static func docking(_ frame: CGRect, toward edge: Edge, screens: [Screen]) -> Placement {
        guard let screen = screen(for: frame, screens: screens),
            isOuter(edge, of: screen, alongside: frame, screens: screens)
        else { return .stay }
        return .dock(edge, dockedFrame(frame, at: edge, on: screen))
    }

    // MARK: Geometry

    /// The display `frame` overlaps most, or the one nearest its center when it overlaps none.
    static func screen(for frame: CGRect, screens: [Screen]) -> Screen? {
        let overlaps = screens.map { (screen: $0, area: area($0.frame.intersection(frame))) }
        if let best = overlaps.max(by: { $0.area < $1.area }), best.area > 0 {
            return best.screen
        }
        return screens.min { distance($0.frame, frame) < distance($1.frame, frame) }
    }

    /// The edge of `screen` that `frame` extends past and by what fraction of its width, if it is an outer edge.
    static func overhang(of frame: CGRect, on screen: Screen, screens: [Screen]) -> (Edge, CGFloat)? {
        let visible = screen.visibleFrame
        let left = (visible.minX - frame.minX) / frame.width
        let right = (frame.maxX - visible.maxX) / frame.width
        let (edge, fraction) = left >= right ? (Edge.left, left) : (Edge.right, right)
        guard fraction > 0, isOuter(edge, of: screen, alongside: frame, screens: screens) else { return nil }
        return (edge, fraction)
    }

    /// Whether no other display lies beyond `edge` of `screen`, level with where `frame` would be docked
    /// (docking keeps it between the menu bar and the Dock), so the part tucked in shows on no display.
    static func isOuter(_ edge: Edge, of screen: Screen, alongside frame: CGRect, screens: [Screen]) -> Bool {
        let band = clamped(frame, into: screen.visibleFrame)
        let beyond = CGRect(
            x: edge == .left ? screen.frame.minX - 1 : screen.frame.maxX, y: band.minY, width: 1,
            height: band.height)
        return !screens.contains { $0 != screen && $0.frame.intersects(beyond) }
    }

    /// A docked shelf tucked in against its edge, with `visibleFraction` of it showing.
    public static func dockedFrame(_ frame: CGRect, at edge: Edge, on screen: Screen) -> CGRect {
        let visible = screen.visibleFrame
        var docked = clamped(frame, into: visible)
        let shown = frame.width * visibleFraction
        docked.origin.x = edge == .left ? visible.minX - (frame.width - shown) : visible.maxX - shown
        return docked
    }

    /// Moves a docked `frame` vertically along its edge so it doesn't overlap other shelves already docked there
    /// (`others`), leaving at least `gap` points between them while staying inside `screen.visibleFrame`. Picks the
    /// nearest free spot; returns `frame` as-is when it already fits or no free spot exists on that edge.
    public static func avoidingOverlap(
        _ frame: CGRect, on screen: Screen, others: [CGRect], gap: CGFloat = 12
    ) -> CGRect {
        let visible = screen.visibleFrame
        let minY = visible.minY
        let maxY = visible.maxY - frame.height
        guard maxY >= minY, !others.isEmpty else { return frame }

        func overlaps(_ y: CGFloat) -> Bool {
            others.contains { other in
                y < other.maxY + gap && y + frame.height > other.minY - gap
            }
        }

        let initialY = min(max(frame.minY, minY), maxY)
        if !overlaps(initialY) {
            return CGRect(x: frame.minX, y: initialY, width: frame.width, height: frame.height)
        }

        // The closest point to `initialY` in any free interval lies on its boundary: beside an occupied shelf or at
        // the edge of the screen's visible area.
        var candidates: [CGFloat] = [minY, maxY]
        for other in others {
            candidates.append(other.minY - gap - frame.height)
            candidates.append(other.maxY + gap)
        }
        let best =
            candidates
            .filter { $0 >= minY - 0.5 && $0 <= maxY + 0.5 }
            .map { min(max($0, minY), maxY) }
            .filter { !overlaps($0) }
            .min { abs($0 - initialY) < abs($1 - initialY) }
        guard let best else { return frame }
        return CGRect(x: frame.minX, y: best, width: frame.width, height: frame.height)
    }

    /// Whether every part of `frame` is on some display, clear of the menu bar and the Dock.
    static func isOnScreen(_ frame: CGRect, screens: [Screen]) -> Bool {
        // Displays don't overlap, so the parts on each add up.
        let covered = screens.reduce(0) { $0 + area($1.visibleFrame.intersection(frame)) }
        return covered >= area(frame) - 0.5
    }

    /// `frame` moved as little as needed to be inside `bounds`; its top left stays inside when it is larger.
    static func clamped(_ frame: CGRect, into bounds: CGRect) -> CGRect {
        var result = frame
        result.origin.x = max(min(frame.minX, bounds.maxX - frame.width), bounds.minX)
        result.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
        return result
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        hypot(a.midX - b.midX, a.midY - b.midY)
    }
}

/// When a docked shelf slides out and back in: shortly after the user starts working with it (pointing at it,
/// dragging over it, its item list open), and a little longer after they stop (ADR 0009).
public struct DockReveal: Sendable {
    public enum Action: Equatable, Sendable {
        /// Nothing to do; any slide decided before is void.
        case stay
        case slideOut(after: Duration)
        case tuckIn(after: Duration)
    }

    public static let outDelay: Duration = .milliseconds(100)
    public static let inDelay: Duration = .milliseconds(400)

    /// Whether the shelf is slid out.
    public private(set) var isOut = false
    /// Docked with the pointer over it: the pointer must leave before working with the shelf slides it out, or
    /// letting go over the strip would bring it straight back.
    private var awaitsLeave = false

    public init() {}

    /// The shelf has just docked, tucked in. `inUse`: whether the pointer is over it.
    public mutating func didDock(inUse: Bool) {
        isOut = false
        awaitsLeave = inUse
    }

    /// The shelf slid out or back in.
    public mutating func didSlide(out: Bool) {
        isOut = out
    }

    /// What to do now that the user works with the shelf, or doesn't.
    public mutating func update(inUse: Bool) -> Action {
        if !inUse {
            awaitsLeave = false
        }
        guard !awaitsLeave, inUse != isOut else { return .stay }
        return inUse ? .slideOut(after: Self.outDelay) : .tuckIn(after: Self.inDelay)
    }
}

/// The pointer's velocity while the user moves a shelf, from its most recent positions, to tell a throw from
/// letting go.
public struct DragVelocity: Sendable {
    /// How far back positions count, in seconds.
    public static let window: Double = 0.1

    private var samples: [(time: Double, point: CGPoint)] = []

    public init() {}

    /// Records where the pointer was at `time` (seconds, on any steady clock such as event timestamps).
    public mutating func add(_ point: CGPoint, at time: Double) {
        samples.append((time, point))
        samples.removeAll { $0.time < time - Self.window }
    }

    /// Points per second over the `window` before `time`: the distance covered in it, over the time since its
    /// first position. Zero once the pointer has been still for the whole window.
    public func velocity(at time: Double) -> CGVector {
        let recent = samples.filter { $0.time >= time - Self.window && $0.time <= time }
        guard let first = recent.first, let last = recent.last, recent.count > 1, time > first.time else {
            return .zero
        }
        let elapsed = time - first.time
        return CGVector(dx: (last.point.x - first.point.x) / elapsed, dy: (last.point.y - first.point.y) / elapsed)
    }
}
