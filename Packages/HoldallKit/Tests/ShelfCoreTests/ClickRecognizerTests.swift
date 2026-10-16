import CoreGraphics
import Testing

@testable import ShelfCore

@Suite("ClickRecognizer")
struct ClickRecognizerTests {
    @Test func pressAndReleaseInPlaceIsAClick() {
        var recognizer = ClickRecognizer()
        recognizer.mouseDown(at: CGPoint(x: 100, y: 100))
        let click1 = recognizer.mouseUp(at: CGPoint(x: 100, y: 100))
        #expect(click1)

        // A hand never holds perfectly still.
        recognizer.mouseDown(at: CGPoint(x: 100, y: 100))
        let click2 = recognizer.mouseUp(at: CGPoint(x: 103, y: 102))
        #expect(click2)
    }

    @Test func pressThatTravelsIsADrag() {
        // Dragging a file out of Finder toward an open shelf starts with a press in Finder.
        var recognizer = ClickRecognizer()
        recognizer.mouseDown(at: CGPoint(x: 100, y: 100))
        let click3 = recognizer.mouseUp(at: CGPoint(x: 400, y: 260))
        #expect(!click3)

        recognizer.mouseDown(at: CGPoint(x: 100, y: 100))
        let click4 = recognizer.mouseUp(at: CGPoint(x: 100, y: 105))
        #expect(!click4)
    }

    @Test func releaseWithoutAPressIsNotAClick() {
        var recognizer = ClickRecognizer()
        let click5 = recognizer.mouseUp(at: CGPoint(x: 100, y: 100))
        #expect(!click5)

        // Each press counts once.
        recognizer.mouseDown(at: CGPoint(x: 10, y: 10))
        let click6 = recognizer.mouseUp(at: CGPoint(x: 10, y: 10))
        #expect(click6)
        let click7 = recognizer.mouseUp(at: CGPoint(x: 10, y: 10))
        #expect(!click7)

        // A press that is set aside (it began on one of Holdall's own windows) doesn't count either.
        recognizer.mouseDown(at: CGPoint(x: 10, y: 10))
        recognizer.reset()
        let click8 = recognizer.mouseUp(at: CGPoint(x: 10, y: 10))
        #expect(!click8)
    }
}
