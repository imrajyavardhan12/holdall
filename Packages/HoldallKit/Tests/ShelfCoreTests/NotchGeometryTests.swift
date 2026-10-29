import AppKit
import Testing

@testable import ShelfCore

@Suite("NotchGeometry")
struct NotchGeometryTests {
    /// A 13-inch laptop display, as AppKit describes it: a 37-point menu bar with the notch between its two halves.
    let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
    let left = CGRect(x: 0, y: 919, width: 642, height: 37)
    let right = CGRect(x: 828, y: 919, width: 642, height: 37)

    // MARK: Where the notch is

    @Test func theNotchIsTheGapBetweenTheMenuBarHalves() {
        let notch = NotchGeometry.notch(screenFrame: screen, topInset: 37, leftArea: left, rightArea: right)
        #expect(notch == CGRect(x: 642, y: 919, width: 186, height: 37))
    }

    @Test func aDisplayWithoutANotchHasNone() {
        // An external display: no inset at the top, and no areas beside a notch.
        #expect(NotchGeometry.notch(screenFrame: screen, topInset: 0, leftArea: nil, rightArea: nil) == nil)
        #expect(NotchGeometry.notch(screenFrame: screen, topInset: 0, leftArea: left, rightArea: right) == nil)
        #expect(NotchGeometry.notch(screenFrame: screen, topInset: 37, leftArea: nil, rightArea: right) == nil)
        // Areas that meet or overlap leave no gap.
        let touching = CGRect(x: 642, y: 919, width: 828, height: 37)
        #expect(NotchGeometry.notch(screenFrame: screen, topInset: 37, leftArea: left, rightArea: touching) == nil)
    }

    @Test func theAreasBesideTheNotchMayBeInTheDisplaysOwnCoordinates() {
        // Only their widths are used, so the notch lands in the same place either way.
        let moved = screen.offsetBy(dx: 1920, dy: -200)
        let notch = NotchGeometry.notch(screenFrame: moved, topInset: 37, leftArea: left, rightArea: right)
        #expect(notch == CGRect(x: 2562, y: 719, width: 186, height: 37))
    }

    @Test func aDisplayOffTheOriginHasItsNotchThere() {
        // The laptop placed to the right of and below an external display.
        let moved = screen.offsetBy(dx: 1920, dy: -200)
        let notch = NotchGeometry.notch(
            screenFrame: moved, topInset: 37, leftArea: left.offsetBy(dx: 1920, dy: -200),
            rightArea: right.offsetBy(dx: 1920, dy: -200))
        #expect(notch == CGRect(x: 2562, y: 719, width: 186, height: 37))
    }

    // MARK: The drop zone

    @Test func theDropZoneHangsFromTheNotch() {
        let notch = CGRect(x: 642, y: 919, width: 186, height: 37)
        let zone = NotchGeometry.dropZone(below: notch, on: screen)
        // Wider than the notch, centred on it, its top at the top of the display.
        #expect(zone.midX == notch.midX)
        #expect(zone.maxY == screen.maxY)
        #expect(zone.width == NotchGeometry.dropZoneSize.width)
        #expect(zone.height == notch.height + NotchGeometry.dropZoneSize.height)
    }

    @Test func theDropZoneStaysOnItsDisplay() {
        // A notch near an edge (a display narrower than the zone would allow): the zone is kept on the display.
        let narrow = CGRect(x: 0, y: 0, width: 360, height: 600)
        let notch = CGRect(x: 10, y: 570, width: 120, height: 30)
        let zone = NotchGeometry.dropZone(below: notch, on: narrow)
        #expect(zone.minX == 0)
        #expect(zone.maxY == narrow.maxY)
    }

    // MARK: The shelf a drop opens

    @Test func aDropOpensTheShelfJustBelowTheZone() {
        let zone = CGRect(x: 585, y: 836, width: 300, height: 120)
        let center = NotchGeometry.shelfCenter(below: zone, shelfSize: CGSize(width: 180, height: 180))
        #expect(center.x == zone.midX)
        // Its top a little below the zone.
        #expect(center.y + 90 == zone.minY - NotchGeometry.shelfGap)
    }

    // MARK: Drag operations

    @Test func aDropCopiesWhenItCan() {
        #expect(DroppedContent.dropOperation(allowedBySource: [.copy, .move, .link]) == .copy)
        #expect(DroppedContent.dropOperation(allowedBySource: [.generic, .link]) == .generic)
        #expect(DroppedContent.dropOperation(allowedBySource: [.link]) == .link)
        // A source that only moves (or allows nothing) isn't taken: a shelf never takes a file away from its place.
        #expect(DroppedContent.dropOperation(allowedBySource: [.move]) == [])
        #expect(DroppedContent.dropOperation(allowedBySource: []) == [])
    }
}
