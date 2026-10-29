import CoreGraphics
import Foundation
import Testing

@testable import ShelfCore

@Suite("NotchApproach")
struct NotchApproachTests {
    /// This MacBook's notch and the zone that hangs from it.
    let notch = CGRect(x: 645, y: 924, width: 179, height: 32)
    let zone = CGRect(x: 585, y: 840, width: 300, height: 116)
    /// Just under the notch, below the menu bar: in the strip.
    let underNotch = CGPoint(x: 735, y: 905)

    @Test func restingUnderTheNotchOpensTheZone() {
        var approach = NotchApproach(notch: notch, zone: zone)
        let open1 = approach.move(to: underNotch, at: 10)
        #expect(!open1)
        // Small movements while resting don't restart the wait.
        let open2 = approach.move(to: CGPoint(x: 738, y: 903), at: 10.1)
        #expect(!open2)
        let open3 = approach.tick(at: 10 + NotchApproach.restDuration - 0.01)
        #expect(!open3)
        let open4 = approach.tick(at: 10 + NotchApproach.restDuration)
        #expect(open4)
        #expect(approach.isOpen)
    }

    @Test func passingThroughDoesNotOpenIt() {
        // A drag on its way to a tab or a toolbar beside or below the notch, crossing the strip.
        var approach = NotchApproach(notch: notch, zone: zone)
        let open5 = approach.move(to: underNotch, at: 10)
        #expect(!open5)
        let open6 = approach.move(to: CGPoint(x: 1000, y: 905), at: 10.1)
        #expect(!open6)
        let open7 = approach.tick(at: 11)
        #expect(!open7)
        #expect(!approach.isOpen)
    }

    @Test func slidingThroughTheStripNeverOpensIt() {
        // A tab dragged across the top of a window at 500 points a second: in the strip for longer than a rest, but
        // never resting. The timer ticks between moves, as the panel's does.
        var approach = NotchApproach(notch: notch, zone: zone)
        var x: CGFloat = 600
        var time: TimeInterval = 10
        while x < 880 {
            _ = approach.move(to: CGPoint(x: x, y: 905), at: time)
            let opened = approach.tick(at: time + 0.007)
            #expect(!opened)
            x += 4
            time += 0.008
        }
        #expect(!approach.isOpen)
    }

    @Test func restingAnywhereElseNeverOpensIt() {
        var approach = NotchApproach(notch: notch, zone: zone)
        // Beside the strip, below it (inside the zone's area, a window's content), and in the menu bar beside the notch.
        for point in [CGPoint(x: 600, y: 905), CGPoint(x: 735, y: 860), CGPoint(x: 900, y: 940)] {
            let open8 = approach.move(to: point, at: 10)
            #expect(!open8)
            let open9 = approach.tick(at: 12)
            #expect(!open9)
        }
        #expect(approach.waitingSince == nil)
    }

    @Test func onceOpenItStaysOpenOverTheZone() {
        var approach = NotchApproach(notch: notch, zone: zone)
        _ = approach.move(to: underNotch, at: 10)
        _ = approach.tick(at: 10.5)
        // Down into the zone to drop there, and up into the notch.
        let open10 = approach.move(to: CGPoint(x: 700, y: 850), at: 11)
        #expect(open10)
        let open11 = approach.move(to: CGPoint(x: 735, y: 945), at: 11.2)
        #expect(open11)
        // Out of the zone: closed, and it takes another rest to open again.
        let open12 = approach.move(to: CGPoint(x: 735, y: 700), at: 12)
        #expect(!open12)
        let open13 = approach.move(to: underNotch, at: 12.1)
        #expect(!open13)
        let open14 = approach.tick(at: 12.2)
        #expect(!open14)
        let open15 = approach.tick(at: 12.1 + NotchApproach.restDuration)
        #expect(open15)
    }

    @Test func theEndOfTheDragClosesIt() {
        var approach = NotchApproach(notch: notch, zone: zone)
        _ = approach.move(to: underNotch, at: 10)
        _ = approach.tick(at: 10.5)
        approach.end()
        #expect(!approach.isOpen)
        #expect(approach.waitingSince == nil)
        let open16 = approach.tick(at: 20)
        #expect(!open16)
    }
}
