import CoreGraphics
import Testing

@testable import ShelfCore

@Suite("PanelGeometry")
struct PanelGeometryTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func growsDownFromTheSameTopCenter() {
        let shelf = CGRect(x: 600, y: 400, width: 180, height: 180)
        let expanded = PanelGeometry.resized(shelf, to: CGSize(width: 340, height: 400), within: screen)
        #expect(expanded == CGRect(x: 520, y: 180, width: 340, height: 400))
        #expect(expanded.midX == shelf.midX)
        #expect(expanded.maxY == shelf.maxY)
    }

    @Test func collapsingReturnsToTheOriginalFrame() {
        let shelf = CGRect(x: 600, y: 400, width: 180, height: 180)
        let expanded = PanelGeometry.resized(shelf, to: CGSize(width: 340, height: 400), within: screen)
        #expect(PanelGeometry.resized(expanded, to: shelf.size, within: screen) == shelf)
    }

    @Test func collapsingNearAnEdgeReturnsToWhereTheShelfWas() {
        // Just above the Dock: opening had to push the list up to stay on screen.
        let shelf = CGRect(x: 600, y: 70, width: 180, height: 180)
        let size = CGSize(width: 340, height: 452)
        let expanded = PanelGeometry.resized(shelf, to: size, within: screen)
        #expect(expanded.minY == 0)
        // Shrinking around the pushed frame would land far above where the shelf was.
        #expect(PanelGeometry.resized(expanded, to: shelf.size, within: screen) != shelf)
        #expect(
            PanelGeometry.collapsed(expanded, to: shelf.size, opened: (from: shelf, to: expanded), within: screen)
                == shelf)
    }

    @Test func collapsingAMovedListShrinksWhereItIsNow() {
        let shelf = CGRect(x: 600, y: 70, width: 180, height: 180)
        let size = CGSize(width: 340, height: 452)
        let expanded = PanelGeometry.resized(shelf, to: size, within: screen)
        let dragged = expanded.offsetBy(dx: -300, dy: 200)
        #expect(
            PanelGeometry.collapsed(dragged, to: shelf.size, opened: (from: shelf, to: expanded), within: screen)
                == PanelGeometry.resized(dragged, to: shelf.size, within: screen))
        // The remembered spot is still kept on screen, e.g. after the display arrangement changed.
        let offScreen = CGRect(x: 1400, y: 70, width: 180, height: 180)
        #expect(
            PanelGeometry.collapsed(expanded, to: shelf.size, opened: (from: offScreen, to: expanded), within: screen)
                .maxX <= screen.maxX)
    }

    @Test func staysOnScreenNearEdges() {
        let nearBottomLeft = CGRect(x: 0, y: 20, width: 180, height: 180)
        let expanded = PanelGeometry.resized(nearBottomLeft, to: CGSize(width: 340, height: 400), within: screen)
        #expect(expanded == CGRect(x: 0, y: 0, width: 340, height: 400))

        let nearTopRight = CGRect(x: 1260, y: 720, width: 180, height: 180)
        let moved = PanelGeometry.resized(nearTopRight, to: CGSize(width: 340, height: 400), within: screen)
        #expect(moved == CGRect(x: 1100, y: 500, width: 340, height: 400))
    }

    @Test func keepsTheTopLeftVisibleWhenLargerThanTheScreen() {
        let small = CGRect(x: 100, y: 100, width: 300, height: 200)
        let shelf = CGRect(x: 50, y: 50, width: 100, height: 100)
        let expanded = PanelGeometry.resized(shelf, to: CGSize(width: 400, height: 300), within: small)
        #expect(expanded.minX == small.minX)
        #expect(expanded.maxY == small.maxY)
    }

    @Test func respectsAScreenThatDoesNotStartAtTheOrigin() {
        let secondary = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let shelf = CGRect(x: -1900, y: 500, width: 180, height: 180)
        let expanded = PanelGeometry.resized(shelf, to: CGSize(width: 340, height: 400), within: secondary)
        #expect(expanded == CGRect(x: -1920, y: 280, width: 340, height: 400))
    }
}
