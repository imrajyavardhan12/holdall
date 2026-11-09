import Foundation
import Testing

@testable import ShelfCore

@Suite("PreviewKeeping")
struct PreviewKeepingTests {
    // MARK: The pile

    @Test func thePileKeepsPreviewsOfOnlyTheItemsItShows() {
        // A thousand pictures dropped at once made a thousand previews, for a pile that shows four.
        let items = Array(1...1000)
        #expect(PileLayout.shownItems(of: items) == [1000, 999, 998, 997])
    }

    @Test func thePileAlsoKeepsThePreviewOfTheItemUnderThoseItShows() {
        // Removing the front item brings it into view: with its preview, not its icon until one is made.
        let items = Array(1...1000)
        #expect(PileLayout.previewedItems(of: items) == [1000, 999, 998, 997, 996])
        #expect(PileLayout.previewedItems(of: [1, 2]) == [2, 1])
    }

    @Test func aSmallPileShowsEveryItemNewestFirst() {
        #expect(PileLayout.shownItems(of: [1, 2]) == [2, 1])
        #expect(PileLayout.shownItems(of: [Int]()).isEmpty)
    }

    // MARK: The list

    @Test func aListKeepsPreviewsOfWhatIsOnScreenAndAMarginAroundIt() {
        let visible = IndexSet(integersIn: 400..<430)
        let wanted = PreviewKeeping.wanted(visible: visible, count: 1000)
        #expect(Set(wanted) == Set(370..<460))
    }

    @Test func whatIsOnScreenLoadsFirstThenOutwardFromIt() {
        let visible = IndexSet(integersIn: 400..<430)
        let wanted = PreviewKeeping.wanted(visible: visible, count: 1000)
        #expect(Array(wanted.prefix(30)) == Array(400..<430))
        let distances = wanted.dropFirst(30).map { $0 < 400 ? 400 - $0 : $0 - 429 }
        #expect(distances == distances.sorted())
    }

    @Test func aFewRowsOnScreenStillGetAMarginWorthScrollingInto() {
        let wanted = PreviewKeeping.wanted(visible: IndexSet(integersIn: 500..<503), count: 1000)
        #expect(Set(wanted) == Set((500 - PreviewKeeping.minimumMargin)..<(503 + PreviewKeeping.minimumMargin)))
    }

    @Test func howManyItKeepsDoesNotDependOnHowLongTheListIs() {
        for count in [100, 1000, 100_000] {
            for start in stride(from: 0, to: count - 20, by: count / 10) {
                let visible = IndexSet(integersIn: start..<(start + 20))
                #expect(PreviewKeeping.wanted(visible: visible, count: count).count <= 20 + 2 * 24)
            }
        }
    }

    @Test func theMarginStopsAtTheEndsOfTheList() {
        let wanted = PreviewKeeping.wanted(visible: IndexSet(integersIn: 0..<10), count: 15)
        #expect(Set(wanted) == Set(0..<15))
        #expect(PreviewKeeping.wanted(visible: [], count: 0).isEmpty)
    }

    @Test func beforeTheListKnowsWhatIsOnScreenItKeepsTheTop() {
        let wanted = PreviewKeeping.wanted(visible: [], count: 1000)
        #expect(wanted == Array(0..<PreviewKeeping.minimumMargin))
    }

    @Test func rowsOnScreenPastTheEndAreLeftOut() {
        // What was on screen before the entries changed.
        let wanted = PreviewKeeping.wanted(visible: IndexSet(integersIn: 90..<120), count: 100)
        #expect(wanted.allSatisfy { 0 <= $0 && $0 < 100 })
        #expect(Array(wanted.prefix(10)) == Array(90..<100))
    }

    // MARK: Keeping up

    @Test func onlyWhatIsWantedAndMissingIsLoaded() {
        let plan = PreviewKeeping.plan(wanted: ["b", "d", "f", "g"], held: ["a", "b", "c"], loading: ["d", "e"])
        #expect(plan.load == ["f", "g"])
    }

    @Test func previewsNoLongerWantedAreDroppedAndTheirLoadsStopped() {
        let plan = PreviewKeeping.plan(wanted: ["b", "d", "f", "g"], held: ["a", "b", "c"], loading: ["d", "e"])
        #expect(plan.drop == ["a", "c"])
        #expect(plan.stop == ["e"])
    }

    @Test func somethingWantedTwiceLoadsOnce() {
        let plan = PreviewKeeping.plan(wanted: ["a", "a", "b"], held: Set<String>(), loading: [])
        #expect(plan.load == ["a", "b"])
    }

    @Test func nothingWantedLetsEverythingGo() {
        let plan = PreviewKeeping.plan(wanted: [String](), held: ["a"], loading: ["b"])
        #expect(plan.load.isEmpty && plan.drop == ["a"] && plan.stop == ["b"])
    }
}
