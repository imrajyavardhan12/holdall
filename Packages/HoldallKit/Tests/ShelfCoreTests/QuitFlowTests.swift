import Testing

@testable import ShelfCore

@Suite("QuitFlow")
struct QuitFlowTests {
    @Test func neverSavesTheOldLocationWhileAnActionIsChangingFiles() {
        var flow = QuitFlow()
        #expect(flow.next(isPreparing: false, hasArrivals: false, changingFiles: true) == .wait(.full))
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: false, hasArrivals: false, changingFiles: true) == .ask(.fileAction))
        #expect(flow.chose(.retry, about: .fileAction) == .prepareAgain)
        // The action returned, but its destination bookmark hasn't.
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .wait(.full))
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: []))
    }

    @Test func waitsForFilesUntilPatienceRunsOut() {
        var flow = QuitFlow()
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .wait(.full))
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: []))
        // The save says whether anything would be lost: a file still being read may be saved another way.
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .save(accepting: []))
    }

    @Test func waitsForFilesQueuedForAHiddenShelfEvenWithNoOpenShelves() {
        var flow = QuitFlow()
        #expect(flow.next(isPreparing: false, hasArrivals: true) == .wait(.full))
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: false, hasArrivals: true) == .ask(.missingItems))
        #expect(flow.chose(.retry, about: .missingItems) == .prepareAgain)
        #expect(flow.next(isPreparing: false, hasArrivals: true) == .wait(.full))
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: []))
    }

    @Test func asksAboutFilesNoSaveWouldMiss() {
        var flow = QuitFlow()
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: true, hasArrivals: true) == .ask(.missingItems))
        #expect(flow.chose(.quit, about: .missingItems) == .carryOn)
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: true, hasArrivals: true) == .save(accepting: [.missingItems]))
    }

    @Test(arguments: [QuitFlow.Problem.missingItems, .writeFailed])
    func quitAnywayOnlyWaitsForWhatIsReady(_ problem: QuitFlow.Problem) {
        var flow = QuitFlow()
        #expect(flow.chose(.quit, about: problem) == .carryOn)
        // Also for files that start to be prepared only after the answer.
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .wait(.handOver))
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .save(accepting: [problem]))
    }

    @Test func consentToOneLossIsNoneToTheOther() {
        var flow = QuitFlow()
        #expect(flow.chose(.quit, about: .writeFailed) == .carryOn)
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: [.writeFailed]))
        flow.runOutOfPatience()
        #expect(flow.next(isPreparing: true, hasArrivals: true) == .ask(.missingItems))
        #expect(flow.chose(.quit, about: .missingItems) == .carryOn)
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: [.writeFailed, .missingItems]))
    }

    @Test func retryWaitsAgainAndForgetsConsent() {
        var flow = QuitFlow()
        _ = flow.chose(.quit, about: .writeFailed)
        flow.runOutOfPatience()
        #expect(flow.chose(.retry, about: .missingItems) == .prepareAgain)
        #expect(flow.next(isPreparing: true, hasArrivals: false) == .wait(.full))
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: []))
    }

    @Test func cancelCancels() {
        var flow = QuitFlow()
        #expect(flow.chose(.cancel, about: .missingItems) == .cancel)
    }

    @Test func aLostFileStopsAQuitUntilTheUserAcceptsLosingFiles() {
        var flow = QuitFlow()
        #expect(flow.stopsForLostFiles)
        _ = flow.chose(.quit, about: .writeFailed)
        #expect(flow.stopsForLostFiles)
        _ = flow.chose(.quit, about: .missingItems)
        #expect(!flow.stopsForLostFiles)
        _ = flow.chose(.retry, about: .writeFailed)
        #expect(flow.stopsForLostFiles)
    }

    @Test func consentToLosingSomeShelvesIsNoneToLosingMore() {
        var flow = QuitFlow()
        #expect(flow.chose(.quit, about: .tooManyShelves(1)) == .carryOn)
        #expect(flow.next(isPreparing: false, hasArrivals: false) == .save(accepting: [.tooManyShelves(1)]))
        #expect(flow.stopsForLostFiles)
    }
}
