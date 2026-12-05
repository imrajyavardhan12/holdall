import CoreGraphics
import Testing

@testable import ShelfCore

@Suite("EdgeDock")
struct EdgeDockTests {
    /// A laptop display with the menu bar at the top and the Dock at the bottom.
    let laptop = EdgeDock.Screen(
        frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 800))
    /// A second display to the right of it.
    let external = EdgeDock.Screen(
        frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1050))

    func shelf(x: CGFloat, y: CGFloat = 400) -> CGRect {
        CGRect(x: x, y: y, width: 200, height: 180)
    }

    // MARK: Docking on release

    @Test func docksWhenMostOfTheThresholdIsPastTheEdge() {
        // 40% of 200 points past the right edge.
        let released = shelf(x: 1440 - 120)
        #expect(
            EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop])
                == .dock(.right, CGRect(x: 1440 - 32, y: 400, width: 200, height: 180)))
    }

    @Test func staysJustShortOfTheThreshold() {
        let released = shelf(x: 1440 - 122)
        #expect(
            EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop])
                == .moveOnScreen(CGRect(x: 1440 - 200, y: 400, width: 200, height: 180)))
    }

    @Test func docksToTheLeftEdgeLeavingTheSameStrip() {
        let released = shelf(x: -100)
        guard
            case .dock(let edge, let frame) = EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop])
        else {
            Issue.record("Expected the shelf to dock")
            return
        }
        #expect(edge == .left)
        #expect(frame == CGRect(x: -168, y: 400, width: 200, height: 180))
        // 16% of the shelf shows.
        #expect(frame.maxX - laptop.visibleFrame.minX == 32)
    }

    @Test func aFlingTowardTheEdgeDocksSooner() {
        // Only 10% past the edge, but thrown toward it.
        let released = shelf(x: 1440 - 180)
        #expect(EdgeDock.placement(forReleased: released, velocityX: 400, screens: [laptop]).isDock)
        #expect(EdgeDock.placement(forReleased: shelf(x: -20), velocityX: -400, screens: [laptop]).isDock)
    }

    @Test func aSlowOrOutwardMoveIsNoFling() {
        let released = shelf(x: 1440 - 180)
        #expect(!EdgeDock.placement(forReleased: released, velocityX: 200, screens: [laptop]).isDock)
        #expect(!EdgeDock.placement(forReleased: released, velocityX: -900, screens: [laptop]).isDock)
    }

    @Test func aFlingThatDoesNotReachTheEdgeDoesNotDock() {
        let released = shelf(x: 1440 - 210)
        #expect(EdgeDock.placement(forReleased: released, velocityX: 2000, screens: [laptop]) == .stay)
    }

    @Test func neverDocksBetweenTwoDisplays() {
        // Half over the edge the laptop shares with the external display.
        let released = shelf(x: 1440 - 100)
        #expect(EdgeDock.placement(forReleased: released, velocityX: 900, screens: [laptop, external]) == .stay)
        #expect(EdgeDock.dockingEdge(for: released, screens: [laptop, external]) == nil)
    }

    @Test func docksAtTheOuterEdgeOfASecondDisplay() {
        let released = shelf(x: 3360 - 100, y: 500)
        #expect(
            EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop, external])
                == .dock(.right, CGRect(x: 3360 - 32, y: 500, width: 200, height: 180)))
    }

    @Test func dockedShelvesStayClearOfADockOnTheSide() {
        // The Dock on the left takes 80 points.
        let screen = EdgeDock.Screen(
            frame: laptop.frame, visibleFrame: CGRect(x: 80, y: 0, width: 1360, height: 875))
        let released = shelf(x: 80 - 100)
        #expect(
            EdgeDock.placement(forReleased: released, velocityX: 0, screens: [screen])
                == .dock(.left, CGRect(x: 80 - 168, y: 400, width: 200, height: 180)))
    }

    @Test func aDockedShelfStaysBetweenTheMenuBarAndTheDock() {
        let released = shelf(x: 1440 - 100, y: 860)
        #expect(
            EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop])
                == .dock(.right, CGRect(x: 1440 - 32, y: 870 - 180, width: 200, height: 180)))
    }

    @Test func neverDocksWhereItsTuckedInPlaceIsLevelWithAnotherDisplay() {
        // A display to the left of the laptop, level with its top part only.
        let left = EdgeDock.Screen(
            frame: CGRect(x: -1000, y: 0, width: 1000, height: 800),
            visibleFrame: CGRect(x: -1000, y: 0, width: 1000, height: 800))
        // Released above that display's top, under the laptop's menu bar: docking would move it down beside it.
        let released = shelf(x: -100, y: 880)
        #expect(EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop]).isDock)
        #expect(
            EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop, left])
                == .moveOnScreen(CGRect(x: 0, y: 690, width: 200, height: 180)))
    }

    @Test func aDockedShelfMovedAlongItsEdgeStaysDocked() {
        // Slid out against the left edge, then moved down.
        let moved = shelf(x: 0, y: 200)
        #expect(
            EdgeDock.placement(forReleased: moved, velocityX: 0, screens: [laptop], dockedTo: .left)
                == .dock(.left, CGRect(x: -168, y: 200, width: 200, height: 180)))
        // A few points off the edge still counts.
        #expect(EdgeDock.placement(forReleased: shelf(x: 6), velocityX: 0, screens: [laptop], dockedTo: .left).isDock)
        // Moved clear of it, it undocks; an undocked shelf there stays.
        #expect(
            EdgeDock.placement(forReleased: shelf(x: 40), velocityX: 0, screens: [laptop], dockedTo: .left) == .stay)
        #expect(EdgeDock.placement(forReleased: moved, velocityX: 0, screens: [laptop]) == .stay)
    }

    @Test func aDockedShelfMovedToTheOtherEdgeDocksThere() {
        #expect(
            EdgeDock.placement(forReleased: shelf(x: 1440 - 100), velocityX: 0, screens: [laptop], dockedTo: .left)
                == .dock(.right, CGRect(x: 1440 - 32, y: 400, width: 200, height: 180)))
    }

    // MARK: Snapping back

    @Test func aShelfFullyOnScreenStays() {
        #expect(EdgeDock.placement(forReleased: shelf(x: 600), velocityX: 0, screens: [laptop]) == .stay)
    }

    @Test func aShelfPartlyOffTheBottomIsPulledBack() {
        let released = shelf(x: 600, y: 20)
        #expect(
            EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop])
                == .moveOnScreen(CGRect(x: 600, y: 70, width: 200, height: 180)))
    }

    @Test func aShelfAcrossTwoDisplaysStays() {
        let released = shelf(x: 1440 - 100, y: 400)
        #expect(EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop, external]) == .stay)
    }

    @Test func aShelfOffEveryDisplayComesBackToTheNearest() {
        let released = shelf(x: 600, y: 2000)
        #expect(
            EdgeDock.placement(forReleased: released, velocityX: 0, screens: [laptop, external])
                == .moveOnScreen(CGRect(x: 600, y: 870 - 180, width: 200, height: 180)))
    }

    @Test func aShelfShowingItsListIsOnlyPulledBack() {
        let released = shelf(x: -100)
        #expect(
            EdgeDock.placement(forReleased: released, velocityX: -900, screens: [laptop], allowsDocking: false)
                == .moveOnScreen(CGRect(x: 0, y: 400, width: 200, height: 180)))
    }

    @Test func withoutDisplaysNothingMoves() {
        #expect(EdgeDock.placement(forReleased: shelf(x: -100), velocityX: 0, screens: []) == .stay)
    }

    // MARK: While dragging

    @Test func previewsTheEdgeItWouldDockTo() {
        #expect(EdgeDock.dockingEdge(for: shelf(x: -80), screens: [laptop]) == .left)
        #expect(EdgeDock.dockingEdge(for: shelf(x: -79), screens: [laptop]) == nil)
        #expect(EdgeDock.dockingEdge(for: shelf(x: 1440 - 120), screens: [laptop]) == .right)
        #expect(EdgeDock.dockingEdge(for: shelf(x: 600), screens: [laptop]) == nil)
    }

    @Test func previewsWhatLettingGoDoes() {
        // A docked shelf slid out and moved along its edge stays docked, and shows it.
        #expect(EdgeDock.dockingEdge(for: shelf(x: 0, y: 200), screens: [laptop], dockedTo: .left) == .left)
        #expect(EdgeDock.dockingEdge(for: shelf(x: 0, y: 200), screens: [laptop]) == nil)
        // With its list open it won't dock.
        #expect(EdgeDock.dockingEdge(for: shelf(x: -100), screens: [laptop], allowsDocking: false) == nil)
    }

    // MARK: Let go with Command

    @Test func aShelfLetGoOfWithCommandStaysWhereItIs() {
        #expect(EdgeDock.freePlacement(for: shelf(x: -100), screens: [laptop]) == .stay)
        // As little showing as a docked shelf still counts.
        #expect(EdgeDock.freePlacement(for: shelf(x: -168), screens: [laptop]) == .stay)
    }

    @Test func aShelfPushedOffEveryDisplayComesBackEvenWithCommand() {
        #expect(
            EdgeDock.freePlacement(for: shelf(x: -190), screens: [laptop])
                == .moveOnScreen(CGRect(x: 0, y: 400, width: 200, height: 180)))
    }

    // MARK: Docked shelves

    @Test func slidesOutFullyAgainstItsEdge() {
        let docked = CGRect(x: -168, y: 400, width: 200, height: 180)
        #expect(EdgeDock.revealedFrame(docked, at: .left, on: laptop) == CGRect(x: 0, y: 400, width: 200, height: 180))
        let right = CGRect(x: 1408, y: 400, width: 200, height: 180)
        #expect(
            EdgeDock.revealedFrame(right, at: .right, on: laptop) == CGRect(x: 1240, y: 400, width: 200, height: 180))
    }

    @Test func aDockedShelfIsOnTheDisplayItsStripShowsOn() {
        let docked = CGRect(x: 3360 - 32, y: 500, width: 200, height: 180)
        #expect(EdgeDock.screen(forDocked: docked, at: .right, screens: [laptop, external]) == external)
        // Docked to the laptop's left edge: all but the strip hangs off it.
        let left = CGRect(x: -168, y: 400, width: 200, height: 180)
        #expect(EdgeDock.screen(forDocked: left, at: .left, screens: [laptop, external]) == laptop)
    }

    @Test func staysDockedToTheSameEdgeWhenDisplaysChange() {
        // The external display was unplugged.
        let docked = CGRect(x: 3360 - 32, y: 900, width: 200, height: 180)
        #expect(
            EdgeDock.redocked(docked, at: .right, screens: [laptop])
                == .dock(.right, CGRect(x: 1440 - 32, y: 870 - 180, width: 200, height: 180)))
    }

    @Test func afterDisplaysChangeADockedShelfSlidOutStaysOut() {
        let out = CGRect(x: 3360 - 200, y: 900, width: 200, height: 180)
        #expect(
            EdgeDock.rearranged(out, dockedTo: .right, slidOut: true, screens: [laptop])
                == .dock(.right, CGRect(x: 1440 - 200, y: 870 - 180, width: 200, height: 180)))
    }

    @Test func withoutDisplaysADockedShelfStaysDocked() {
        let docked = CGRect(x: 1440 - 32, y: 400, width: 200, height: 180)
        #expect(EdgeDock.rearranged(docked, dockedTo: .right, slidOut: false, screens: []) == .stay)
    }

    @Test func afterDisplaysChangeAnUndockedShelfComesBackOnlyIfLost() {
        // Its display was unplugged.
        let lost = CGRect(x: 2000, y: 400, width: 200, height: 180)
        #expect(
            EdgeDock.rearranged(lost, dockedTo: nil, slidOut: false, screens: [laptop])
                == .moveOnScreen(CGRect(x: 1240, y: 400, width: 200, height: 180)))
        #expect(EdgeDock.rearranged(shelf(x: 600), dockedTo: nil, slidOut: false, screens: [laptop]) == .stay)
    }

    @Test func undocksWhenItsEdgeNowLeadsToAnotherDisplay() {
        // Docked to the laptop's right edge; then a display was plugged in on that side.
        let docked = CGRect(x: 1440 - 32, y: 400, width: 200, height: 180)
        #expect(
            EdgeDock.redocked(docked, at: .right, screens: [laptop, external])
                == .moveOnScreen(CGRect(x: 1240, y: 400, width: 200, height: 180)))
    }

    @Test func avoidingOverlapLeavesAClearSpotAlone() {
        let docked = CGRect(x: 1408, y: 400, width: 200, height: 180)
        let other = CGRect(x: 1408, y: 100, width: 200, height: 180)
        #expect(EdgeDock.avoidingOverlap(docked, on: laptop, others: [other]) == docked)
    }

    @Test func avoidingOverlapStepsToTheNearestFreeSpotAlongTheEdge() {
        let existing = CGRect(x: 1408, y: 400, width: 200, height: 180)
        // Dropped slightly above center of `existing`: nudges above it with the gap.
        let above = CGRect(x: 1408, y: 440, width: 200, height: 180)
        #expect(
            EdgeDock.avoidingOverlap(above, on: laptop, others: [existing], gap: 12)
                == CGRect(x: 1408, y: 592, width: 200, height: 180))
        // Dropped slightly below center of `existing`: nudges below it.
        let below = CGRect(x: 1408, y: 360, width: 200, height: 180)
        #expect(
            EdgeDock.avoidingOverlap(below, on: laptop, others: [existing], gap: 12)
                == CGRect(x: 1408, y: 208, width: 200, height: 180))
    }

    @Test func avoidingOverlapSkipsOverAStackOfDockedShelves() {
        let first = CGRect(x: 1408, y: 400, width: 200, height: 180)
        let second = CGRect(x: 1408, y: 208, width: 200, height: 180)
        let dropped = CGRect(x: 1408, y: 390, width: 200, height: 180)
        #expect(
            EdgeDock.avoidingOverlap(dropped, on: laptop, others: [first, second], gap: 12)
                == CGRect(x: 1408, y: 592, width: 200, height: 180))
    }

    @Test func avoidingOverlapStaysPutWhenTheEdgeIsFull() {
        // Screen visible height is 800 (70..870); four 180pt shelves with 12pt gaps leave no room for a fifth.
        let full = [70, 262, 454, 646].map { CGRect(x: 1408, y: CGFloat($0), width: 200, height: 180) }
        let dropped = CGRect(x: 1408, y: 400, width: 200, height: 180)
        #expect(EdgeDock.avoidingOverlap(dropped, on: laptop, others: full, gap: 12) == dropped)
    }

    @Test func dockingAnUndockedShelfUsesTheDisplayItMostlySitsOn() {
        // 80% on laptop, 20% over the seam onto external: docking left should dock to laptop's outer left edge.
        let straddling = shelf(x: 1440 - 160)
        #expect(
            EdgeDock.docking(straddling, toward: .left, screens: [laptop, external])
                == .dock(.left, CGRect(x: -168, y: 400, width: 200, height: 180)))
        // Right edge of laptop borders external, so docking right stays put.
        #expect(EdgeDock.docking(straddling, toward: .right, screens: [laptop, external]) == .stay)
    }
}

@Suite("DockReveal")
struct DockRevealTests {
    @Test func slidesOutWhenUsedAndBackInAfter() {
        var reveal = DockReveal()
        reveal.didDock(inUse: false)
        #expect(reveal.update(inUse: true) == .slideOut(after: DockReveal.outDelay))
        reveal.didSlide(out: true)
        #expect(reveal.isOut)
        #expect(reveal.update(inUse: false) == .tuckIn(after: DockReveal.inDelay))
        reveal.didSlide(out: false)
        #expect(!reveal.isOut)
    }

    @Test func comingBackBeforeItTucksInKeepsItOut() {
        var reveal = DockReveal()
        reveal.didDock(inUse: false)
        reveal.didSlide(out: true)
        #expect(reveal.update(inUse: false) == .tuckIn(after: DockReveal.inDelay))
        // Back before the delay ran out: nothing to do, and the pending tuck-in is void.
        #expect(reveal.update(inUse: true) == .stay)
    }

    @Test func thePointerThatDockedItMustLeaveFirst() {
        var reveal = DockReveal()
        // Let go over the shelf: the pointer is over its strip now.
        reveal.didDock(inUse: true)
        #expect(reveal.update(inUse: true) == .stay)
        #expect(reveal.update(inUse: false) == .stay)
        #expect(reveal.update(inUse: true) == .slideOut(after: DockReveal.outDelay))
    }

    @Test func dockingTucksItIn() {
        var reveal = DockReveal()
        reveal.didSlide(out: true)
        reveal.didDock(inUse: false)
        #expect(!reveal.isOut)
        #expect(reveal.update(inUse: false) == .stay)
    }
}

@Suite("DragVelocity")
struct DragVelocityTests {
    @Test func measuresTheRecentSpeed() {
        var velocity = DragVelocity()
        for step in 0...10 {
            velocity.add(CGPoint(x: Double(step) * 10, y: 0), at: Double(step) * 0.01)
        }
        let measured = velocity.velocity(at: 0.1)
        #expect(abs(measured.dx - 1000) < 0.001)
        #expect(measured.dy == 0)
    }

    @Test func onlyTheLastMomentCounts() {
        var velocity = DragVelocity()
        // Slow for a second, then a quick flick to the left.
        for step in 0...100 {
            velocity.add(CGPoint(x: Double(step), y: 0), at: Double(step) * 0.01)
        }
        for step in 1...5 {
            velocity.add(CGPoint(x: 100 - Double(step) * 40, y: 0), at: 1 + Double(step) * 0.01)
        }
        #expect(velocity.velocity(at: 1.05).dx < -1000)
    }

    @Test func aPauseBeforeLettingGoIsNoFling() {
        var velocity = DragVelocity()
        for step in 0...10 {
            velocity.add(CGPoint(x: Double(step) * 10, y: 0), at: Double(step) * 0.01)
        }
        // The pointer stopped; the release comes later.
        #expect(velocity.velocity(at: 0.5) == .zero)
    }

    @Test func slowsDownAsThePointerComesToRest() {
        var velocity = DragVelocity()
        for step in 0...10 {
            velocity.add(CGPoint(x: Double(step) * 10, y: 0), at: Double(step) * 0.01)
        }
        // Released 50 ms after the last move: half the window was spent still.
        let measured = velocity.velocity(at: 0.15)
        #expect(measured.dx > 0 && measured.dx < 1000)
    }

    @Test func oneSampleIsNoMotion() {
        var velocity = DragVelocity()
        velocity.add(CGPoint(x: 5, y: 5), at: 1)
        #expect(velocity.velocity(at: 1) == .zero)
        #expect(DragVelocity().velocity(at: 1) == .zero)
    }
}

extension EdgeDock.Placement {
    fileprivate var isDock: Bool {
        if case .dock = self { true } else { false }
    }
}
