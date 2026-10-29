import CoreGraphics
import Foundation
import Testing

@testable import ShelfCore

@Suite("NewShelfPlacement")
struct NewShelfPlacementTests {
    /// A laptop display with the menu bar on top and the Dock at the bottom, and a display to its right.
    let laptop = EdgeDock.Screen(
        frame: CGRect(x: 0, y: 0, width: 1470, height: 956), visibleFrame: CGRect(x: 0, y: 70, width: 1470, height: 853)
    )
    let external = EdgeDock.Screen(
        frame: CGRect(x: 1470, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 1470, y: 0, width: 1920, height: 1055))
    let size = CGSize(width: 180, height: 180)

    // MARK: Under the pointer

    @Test func opensCentredOnThePointer() {
        let frame = NewShelfPlacement.centered(on: CGPoint(x: 700, y: 500), size: size, screens: [laptop, external])
        #expect(frame == CGRect(x: 610, y: 410, width: 180, height: 180))
    }

    @Test func staysClearOfTheMenuBarTheDockAndTheEdges() {
        let screens = [laptop, external]
        #expect(
            NewShelfPlacement.centered(on: CGPoint(x: 20, y: 950), size: size, screens: screens).origin
                == CGPoint(x: 0, y: 743))
        #expect(
            NewShelfPlacement.centered(on: CGPoint(x: 700, y: 10), size: size, screens: screens).origin
                == CGPoint(x: 610, y: 70))
    }

    @Test func staysOnTheDisplayThePointerIsOn() {
        // Near the edge shared with the external display: kept on the laptop, not across both.
        let frame = NewShelfPlacement.centered(on: CGPoint(x: 1460, y: 500), size: size, screens: [laptop, external])
        #expect(frame.origin == CGPoint(x: 1290, y: 410))
        let onExternal = NewShelfPlacement.centered(
            on: CGPoint(x: 1480, y: 500), size: size, screens: [laptop, external])
        #expect(onExternal.origin == CGPoint(x: 1470, y: 410))
    }

    @Test func aShelfAlreadyAtThePointMovesTheNewOneDownAndRight() {
        // Two drops onto the notch open two shelves at the same point: the second steps aside, or it would hide
        // the first.
        let first = NewShelfPlacement.centered(on: CGPoint(x: 700, y: 500), size: size, screens: [laptop])
        let second = NewShelfPlacement.centered(
            on: CGPoint(x: 700, y: 500), size: size, screens: [laptop], occupied: [first.origin])
        #expect(second.origin == CGPoint(x: 634, y: 386))
        // Somewhere else, nothing moves.
        let elsewhere = NewShelfPlacement.centered(
            on: CGPoint(x: 300, y: 300), size: size, screens: [laptop], occupied: [first.origin])
        #expect(elsewhere.origin == CGPoint(x: 210, y: 210))
    }

    @Test func shelvesAtAFixedPointStepAsideAsFarAsTheDisplayAllows() {
        // Five drops onto the notch, each shelf left open: five shelves, none hiding another.
        var origins: [CGPoint] = []
        for _ in 0..<5 {
            let frame = NewShelfPlacement.centered(
                on: CGPoint(x: 700, y: 650), size: size, screens: [laptop], occupied: origins)
            origins.append(frame.origin)
        }
        #expect(Set(origins.map { "\($0)" }).count == 5)
    }

    /// Opens `count` shelves one after another, each with the earlier ones open, and returns their origins.
    private func openings(_ count: Int, _ place: ([CGPoint]) -> CGRect?) -> [CGPoint] {
        var origins: [CGPoint] = []
        for _ in 0..<count {
            if let frame = place(origins) { origins.append(frame.origin) }
        }
        return origins
    }

    @Test func noShelfOpensOnAnotherWhileThereIsRoom() {
        // Near the right edge: down and to the right has room for one step only; then another way.
        let nearEdge = openings(3) {
            NewShelfPlacement.centered(on: CGPoint(x: 1350, y: 500), size: size, screens: [laptop], occupied: $0)
        }
        #expect(Set(nearEdge.map { "\($0)" }).count == 3)
        // One step from the bottom-right corner.
        let corner = openings(3) {
            NewShelfPlacement.atLastPlace(CGPoint(x: 1266, y: 94), size: size, screens: [laptop], occupied: $0)
        }
        #expect(Set(corner.map { "\($0)" }).count == 3)
        // Five shakes at one point: every shelf under the pointer, none on another.
        let pointer = CGPoint(x: 700, y: 500)
        let shaken = openings(5) {
            NewShelfPlacement.underPointer(pointer, size: size, screens: [laptop], occupied: $0)
        }
        #expect(Set(shaken.map { "\($0)" }).count == 5)
        #expect(shaken.allSatisfy { CGRect(origin: $0, size: size).contains(pointer) })
    }

    // MARK: Under the pointer, for a drag

    @Test func aShelfForADragStaysUnderThePointer() {
        // A shake against the left edge, over a shelf pushed there: the new shelf must stay under the pointer, or
        // the drop would land on the old one.
        let pointer = CGPoint(x: 10, y: 500)
        let first = NewShelfPlacement.underPointer(pointer, size: size, screens: [laptop], occupied: [])
        let second = NewShelfPlacement.underPointer(pointer, size: size, screens: [laptop], occupied: [first.origin])
        #expect(second.contains(pointer))
        // In the open, it steps aside, still under the pointer.
        let open = CGPoint(x: 700, y: 500)
        let taken = NewShelfPlacement.underPointer(open, size: size, screens: [laptop], occupied: [])
        let next = NewShelfPlacement.underPointer(open, size: size, screens: [laptop], occupied: [taken.origin])
        #expect(next.origin != taken.origin && next.contains(open))
    }

    @Test func aShelfThatCantBeUnderThePointerStillStepsAside() {
        // Over the Dock, outside the visible part of the display: pulled on screen, no shelf there is under the
        // pointer anyway, so it steps aside as any other.
        let pointer = CGPoint(x: 700, y: 30)
        let first = NewShelfPlacement.underPointer(pointer, size: size, screens: [laptop], occupied: [])
        #expect(!first.contains(pointer))
        let second = NewShelfPlacement.underPointer(pointer, size: size, screens: [laptop], occupied: [first.origin])
        #expect(second.origin != first.origin)
    }

    @Test func aPointerOnNoDisplayUsesTheFirst() {
        let frame = NewShelfPlacement.centered(on: CGPoint(x: -500, y: 500), size: size, screens: [laptop, external])
        #expect(frame.origin == CGPoint(x: 0, y: 410))
    }

    // MARK: Where the last one was left

    @Test func opensWhereTheLastShelfWasLeft() {
        let frame = NewShelfPlacement.atLastPlace(
            CGPoint(x: 300, y: 200), size: size, screens: [laptop, external], occupied: [])
        #expect(frame == CGRect(x: 300, y: 200, width: 180, height: 180))
    }

    @Test func aPlaceNoDisplayShowsAnyMoreIsNoPlace() {
        // The external display it was on is gone.
        let frame = NewShelfPlacement.atLastPlace(
            CGPoint(x: 2000, y: 400), size: size, screens: [laptop], occupied: [])
        #expect(frame == nil)
    }

    @Test func aPlacePartlyOffItsDisplayIsPulledOn() {
        // The Dock grew since: the place now reaches under it.
        let frame = NewShelfPlacement.atLastPlace(
            CGPoint(x: 1350, y: 40), size: size, screens: [laptop, external], occupied: [])
        #expect(frame?.origin == CGPoint(x: 1290, y: 70))
    }

    @Test func aPlaceUnderTheDockOrMenuBarIsPulledOnItsDisplay() {
        // Left against the edge, then the Dock moved to that side and grew over the shelf's centre: the display
        // still shows the place, so the shelf opens beside the Dock, not under the pointer.
        let dockOnLeft = EdgeDock.Screen(
            frame: laptop.frame, visibleFrame: CGRect(x: 130, y: 0, width: 1340, height: 923))
        let frame = NewShelfPlacement.atLastPlace(
            CGPoint(x: 0, y: 400), size: size, screens: [dockOnLeft], occupied: [])
        #expect(frame?.origin == CGPoint(x: 130, y: 400))
        // Under the menu bar.
        let top = NewShelfPlacement.atLastPlace(
            CGPoint(x: 400, y: 860), size: size, screens: [laptop], occupied: [])
        #expect(top?.origin == CGPoint(x: 400, y: 743))
    }

    @Test func aShelfThereAlreadyMovesTheNewOneDownAndRight() {
        let place = CGPoint(x: 300, y: 500)
        let second = NewShelfPlacement.atLastPlace(place, size: size, screens: [laptop], occupied: [place])
        #expect(second?.origin == CGPoint(x: 324, y: 476))
        let third = NewShelfPlacement.atLastPlace(
            place, size: size, screens: [laptop], occupied: [place, CGPoint(x: 324, y: 476)])
        #expect(third?.origin == CGPoint(x: 348, y: 452))
    }

    @Test func inACornerItStepsTheWayThereIsRoom() {
        // Near the bottom right, down and to the right would leave the display: it steps up and to the left.
        let place = CGPoint(x: 1290, y: 70)
        let frame = NewShelfPlacement.atLastPlace(place, size: size, screens: [laptop], occupied: [place])
        #expect(frame?.origin == CGPoint(x: 1266, y: 94))
    }

    // MARK: Saved place

    @Test func theLastPlaceSurvivesSaving() throws {
        let place = LastShelfPlace(origin: CGPoint(x: 312.5, y: 200))
        let decoded = LastShelfPlace(data: try place.encoded())
        #expect(decoded == place)
        #expect(try String(decoding: place.encoded(), as: UTF8.self) == #"{"version":1,"x":312.5,"y":200}"#)
    }

    @Test func anUnreadablePlaceIsNoPlace() {
        // It is only where a shelf was last left, replaced by the next move: unreadable, the pointer is used.
        #expect(LastShelfPlace(data: Data(#"{"version":2,"x":1,"y":2}"#.utf8)) == nil)
        #expect(LastShelfPlace(data: Data("damaged".utf8)) == nil)
    }
}
