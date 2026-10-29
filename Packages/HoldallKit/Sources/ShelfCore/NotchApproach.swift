import CoreGraphics
import Foundation

/// When a drag in another app opens the notch's drop zone (ADR 0015): after it rests a moment in a strip just under
/// the notch, below the menu bar. A drag that reaches the menu bar makes macOS show Mission Control, so the zone opens
/// before that; and only after a rest, so a drag passing on its way to a tab or a toolbar near the top of a window
/// never opens it over its target.
///
/// Resting means staying within a few points: a drag that keeps moving through the strip (faster than a
/// hand drifts, 20 points a second) never opens it.
/// Fed with the drag's positions and times, and ticked while it rests (a resting pointer sends no events). Times are
/// in seconds on one clock (system uptime).
public struct NotchApproach: Sendable {
    /// How long a drag rests in the strip before the zone opens.
    public static let restDuration: TimeInterval = 0.3
    /// How far a resting pointer may drift (a hand is never quite still). Moving further starts the wait again.
    static let restTolerance: CGFloat = 6

    /// Under the notch: its width and a little more, from the bottom of the menu bar down.
    let strip: CGRect
    /// Where an open zone stays open: the zone and a margin round it.
    let openArea: CGRect

    public private(set) var isOpen = false
    /// When the drag came to rest in the strip, while it rests there.
    public private(set) var waitingSince: TimeInterval?
    /// Where it came to rest.
    private var restingAt: CGPoint?

    public init(notch: CGRect, zone: CGRect) {
        strip = CGRect(x: notch.minX - 20, y: notch.minY - 40, width: notch.width + 40, height: 40)
        openArea = zone.insetBy(dx: -20, dy: -20)
    }

    /// The drag is at `point`. Returns whether the zone is open.
    public mutating func move(to point: CGPoint, at time: TimeInterval) -> Bool {
        if isOpen {
            if !openArea.contains(point) {
                isOpen = false
                waitingSince = nil
                restingAt = nil
            }
        } else if strip.contains(point) {
            // A drag that keeps moving never rests: each move further than a hand's drift starts the wait again.
            if let restingAt, hypot(point.x - restingAt.x, point.y - restingAt.y) <= Self.restTolerance {
                return isOpen
            }
            waitingSince = time
            restingAt = point
        } else {
            waitingSince = nil
            restingAt = nil
        }
        return isOpen
    }

    /// Time passes with the drag where it was. Returns whether the zone is open.
    public mutating func tick(at time: TimeInterval) -> Bool {
        if !isOpen, let since = waitingSince, time - since >= Self.restDuration {
            isOpen = true
        }
        return isOpen
    }

    /// The drag ended.
    public mutating func end() {
        isOpen = false
        waitingSince = nil
        restingAt = nil
    }
}
