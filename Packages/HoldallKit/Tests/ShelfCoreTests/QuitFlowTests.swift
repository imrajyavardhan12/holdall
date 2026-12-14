import Testing

@testable import ShelfCore

@Suite("QuitFlow")
struct QuitFlowTests {
    @Test func waitsForFilesUntilPatienceRunsOut() {
        var flow = QuitFlow()
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .wait)
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: []))
        // The save says whether anything would be lost: a file still being read may be saved another way.
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .save(accepting: []))
    }

    @Test func asksAboutFilesNoSaveWouldMiss() {
        var flow = QuitFlow()
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: true, hasArrivals: true) == .ask(.missingItems))
        #expect(flow.chose(.quit, about: .missingItems, isPreparing: true) == .stopPreparing)
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: [.missingItems]))
    }

    @Test func quitAnywayTakesWhatIsReadyFirst() {
        var flow = QuitFlow()
        flow.runOutOfPatience()
        #expect(flow.chose(.quit, about: .missingItems, isPreparing: true) == .stopPreparing)
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .wait)
        // Something that doesn't stop can't hold up quitting for good, nor is it asked about twice.
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: true, hasArrivals: true) == .save(accepting: [.missingItems]))
    }

    @Test func consentToOneLossIsNoneToTheOther() {
        var flow = QuitFlow()
        #expect(flow.chose(.quit, about: .writeFailed, isPreparing: false) == .carryOn)
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: [.writeFailed]))
        #expect(flow.chose(.quit, about: .missingItems, isPreparing: false) == .carryOn)
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: [.writeFailed, .missingItems]))
    }

    @Test func retryWaitsAgainAndForgetsConsent() {
        var flow = QuitFlow()
        _ = flow.chose(.quit, about: .writeFailed, isPreparing: false)
        flow.runOutOfPatience()
        #expect(flow.chose(.retry, about: .missingItems, isPreparing: true) == .prepareAgain)
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .wait)
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: []))
    }

    @Test func cancelCancels() {
        var flow = QuitFlow()
        #expect(flow.chose(.cancel, about: .missingItems, isPreparing: true) == .cancel)
    }
}
