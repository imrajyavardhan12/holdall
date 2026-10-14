import Testing

@testable import ShelfCore

@Suite("PileLayout")
struct PileLayoutTests {
    @Test func emptyShelfHasNoLayers() {
        #expect(PileLayout.layers(forItemCount: 0).isEmpty)
        #expect(PileLayout.layers(forItemCount: -3).isEmpty)
    }

    @Test func singleItemLiesFlat() {
        #expect(PileLayout.layers(forItemCount: 1) == [.init(angle: 0, yOffset: 0, opacity: 1)])
    }

    @Test func layersBehindTheFrontAlternateSides() {
        let angles = PileLayout.layers(forItemCount: 4).map(\.angle)
        #expect(angles[0] == 0)
        for (behind, nextBehind) in zip(angles.dropFirst(), angles.dropFirst(2)) {
            #expect(behind.sign != nextBehind.sign)
        }
    }

    @Test func tiltGrowsWithDepth() {
        let magnitudes = PileLayout.layers(forItemCount: 4).map { abs($0.angle) }
        #expect(magnitudes[1] > 0)
        #expect(magnitudes[3] > magnitudes[1])
    }

    @Test func visibleLayersAreCapped() {
        #expect(PileLayout.layers(forItemCount: 50).count == PileLayout.maximumVisibleLayers)
    }

    @Test func onlyTheDeepestVisibleLayerFades() {
        #expect(PileLayout.layers(forItemCount: 3).allSatisfy { $0.opacity == 1 })
        let deep = PileLayout.layers(forItemCount: 9)
        #expect(deep.prefix(3).allSatisfy { $0.opacity == 1 })
        #expect(deep[3].opacity < 1)
    }
}
