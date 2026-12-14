import Foundation
import Testing

@testable import ShelfCore

@Suite("FolderWatch")
struct FolderWatchTests {
    private func entry(_ name: String, size: Int64? = 10, modified: TimeInterval = 0) -> FolderWatch.Entry {
        FolderWatch.Entry(name: name, size: size, modified: Date(timeIntervalSinceReferenceDate: modified))
    }

    @Test func whatWasThereAlreadyIsNeverTaken() {
        var watch = FolderWatch(existing: [entry("old.pdf")])
        #expect(watch.look(at: [entry("old.pdf", size: 20, modified: 5)], time: 0).isEmpty)
        #expect(watch.look(at: [entry("old.pdf", size: 20, modified: 5)], time: 10).isEmpty)
        #expect(!watch.isWaiting)
    }

    @Test func aNewFileIsTakenOnceItHasHeldStillForASettlingTime() {
        var watch = FolderWatch(existing: [])
        #expect(watch.look(at: [entry("new.pdf")], time: 0).isEmpty)
        #expect(watch.isWaiting)
        #expect(watch.look(at: [entry("new.pdf")], time: 0.5).isEmpty)
        #expect(watch.look(at: [entry("new.pdf")], time: 1.0) == ["new.pdf"])
        #expect(watch.checked("new.pdf", meetsRules: true, time: 1.0) == true)
        #expect(!watch.isWaiting)
        // Once only.
        #expect(watch.look(at: [entry("new.pdf")], time: 5).isEmpty)
    }

    @Test func onlyUnreadableFilesAreCheckedAgain() {
        var watch = FolderWatch(existing: [])
        let files = [entry("ready.txt"), entry("ignored.jpg"), entry("waiting.txt")]
        _ = watch.look(at: files, time: 0)
        #expect(watch.look(at: files, time: 1) == ["ignored.jpg", "ready.txt", "waiting.txt"])
        #expect(watch.checked("ready.txt", meetsRules: true, time: 1) == true)
        #expect(watch.checked("ignored.jpg", meetsRules: false, time: 1) == false)
        #expect(watch.checked("waiting.txt", meetsRules: nil, time: 1) == false)
        #expect(watch.isWaiting)
        #expect(watch.look(at: files, time: 2) == ["waiting.txt"])
        #expect(watch.checked("waiting.txt", meetsRules: true, time: 2) == true)
        #expect(!watch.isWaiting)
    }

    @Test func aFileBeingCheckedHoldsUpNoOther() {
        var watch = FolderWatch(existing: [])
        let batch = (1...300).map { entry("slow \($0).txt") }
        _ = watch.look(at: batch, time: 0)
        #expect(watch.look(at: batch, time: 1).count == 300)
        #expect(watch.nextLookDelay(at: 1) == nil)
        // One has answered by the time another file arrives.
        #expect(watch.checked("slow 1.txt", meetsRules: true, time: 1) == true)
        let all = batch + [entry("new.txt")]
        #expect(watch.look(at: all, time: 30).isEmpty)
        #expect(watch.nextLookDelay(at: 30) == .seconds(1))
        #expect(watch.look(at: all, time: 31) == ["new.txt"])
        #expect(watch.checked("new.txt", meetsRules: true, time: 31) == true)
        // Answers count however late, once each. Those still out go along when the folder moves.
        #expect(watch.checked("slow 2.txt", meetsRules: true, time: 31) == true)
        #expect(watch.checked("slow 2.txt", meetsRules: true, time: 31) == false)
        #expect(watch.arrivingNames == Set(batch.dropFirst(2).map(\.name)))
    }

    @Test func anAnswerAboutAFileThatChangedOrWentDoesNotCount() {
        var watch = FolderWatch(existing: [])
        let files = [entry("grown.txt"), entry("gone.txt")]
        _ = watch.look(at: files, time: 0)
        _ = watch.look(at: files, time: 1)
        let grown = entry("grown.txt", size: 20)
        #expect(watch.look(at: [grown], time: 2).isEmpty)
        #expect(watch.checked("grown.txt", meetsRules: true, time: 2) == false)
        #expect(watch.checked("gone.txt", meetsRules: true, time: 2) == false)
        #expect(watch.look(at: [grown], time: 3) == ["grown.txt"])
        #expect(watch.checked("grown.txt", meetsRules: true, time: 3) == true)
    }

    @Test func aFileThatStaysUnreadableBacksOffWithoutDelayingANewArrival() {
        var watch = FolderWatch(existing: [])
        let waiting = entry("waiting.txt")
        func look(_ files: [FolderWatch.Entry], at time: TimeInterval) -> [String] {
            let due = watch.look(at: files, time: time)
            for name in due { _ = watch.checked(name, meetsRules: nil, time: time) }
            return due
        }
        _ = look([waiting], at: 0)
        #expect(look([waiting], at: 1) == ["waiting.txt"])
        #expect(watch.nextLookDelay(at: 1) == .seconds(1))
        #expect(look([waiting], at: 10) == ["waiting.txt"])
        #expect(watch.nextLookDelay(at: 10) == .seconds(60))

        let both = [waiting, entry("new.txt")]
        _ = look(both, at: 11)
        #expect(watch.nextLookDelay(at: 11) == .seconds(1))
        #expect(watch.look(at: both, time: 12) == ["new.txt", "waiting.txt"])
        #expect(watch.nextLookDelay(at: 12) == nil)
    }

    @Test func aFileReadLongAfterItSettledStillGetsItsQuickRetries() {
        var watch = FolderWatch(existing: [])
        let file = [entry("late.txt")]
        _ = watch.look(at: file, time: 0)
        _ = watch.look(at: file, time: 1)
        // Its turn came behind a long line of others.
        #expect(watch.checked("late.txt", meetsRules: nil, time: 20) == false)
        #expect(watch.nextLookDelay(at: 20) == .seconds(1))
        #expect(watch.look(at: file, time: 21) == ["late.txt"])
        #expect(watch.checked("late.txt", meetsRules: nil, time: 25) == false)
        #expect(watch.nextLookDelay(at: 25) == .seconds(60))
    }

    @Test func anUnreadableFileCannotTakeEveryTurnFromItsNeighbour() {
        var watch = FolderWatch(existing: [])
        let files = [entry("first"), entry("healthy")]
        _ = watch.look(at: files, time: 0)
        // The healthy file is still being read when the first one fails.
        #expect(watch.look(at: files, time: 1) == ["first", "healthy"])
        #expect(watch.checked("first", meetsRules: nil, time: 6) == false)
        #expect(watch.look(at: files, time: 6).isEmpty)
        #expect(watch.checked("healthy", meetsRules: true, time: 6) == true)
        #expect(watch.look(at: files, time: 7) == ["first"])
    }

    @Test func aFileStillGrowingWaits() {
        var watch = FolderWatch(existing: [])
        _ = watch.look(at: [entry("big.zip", size: 0)], time: 0)
        #expect(watch.look(at: [entry("big.zip", size: 100)], time: 1).isEmpty)
        #expect(watch.look(at: [entry("big.zip", size: 200, modified: 2)], time: 2).isEmpty)
        #expect(watch.look(at: [entry("big.zip", size: 200, modified: 2)], time: 2.9).isEmpty)
        #expect(watch.look(at: [entry("big.zip", size: 200, modified: 2)], time: 3) == ["big.zip"])
    }

    @Test func partialDownloadsAndHiddenFilesAreLeftAlone() {
        #expect(!FolderWatch.mayTake("report.pdf.crdownload"))
        #expect(!FolderWatch.mayTake("report.pdf.download"))
        #expect(!FolderWatch.mayTake("movie.mkv.part"))
        #expect(!FolderWatch.mayTake("Archive.zip.PARTIAL"))
        #expect(!FolderWatch.mayTake(".DS_Store"))
        #expect(!FolderWatch.mayTake(".Screenshot 2026.png"))
        #expect(!FolderWatch.mayTake("Icon\r"))
        #expect(FolderWatch.mayTake("partial notes.txt"))
        #expect(FolderWatch.mayTake("report.pdf"))

        var watch = FolderWatch(existing: [])
        _ = watch.look(at: [entry("report.pdf.crdownload")], time: 0)
        #expect(!watch.isWaiting)
        #expect(watch.look(at: [entry("report.pdf.crdownload")], time: 5).isEmpty)
        // Renamed when the download finishes: a new file, under its real name.
        _ = watch.look(at: [entry("report.pdf")], time: 6)
        #expect(watch.look(at: [entry("report.pdf")], time: 7) == ["report.pdf"])
    }

    @Test func aFileRemovedAndAddedAgainIsNewAgain() {
        var watch = FolderWatch(existing: [entry("a.txt")])
        _ = watch.look(at: [], time: 0)
        _ = watch.look(at: [entry("a.txt")], time: 1)
        #expect(watch.look(at: [entry("a.txt")], time: 2) == ["a.txt"])
    }

    @Test func aFileGoneBeforeItSettledIsForgotten() {
        var watch = FolderWatch(existing: [])
        _ = watch.look(at: [entry("temp.txt")], time: 0)
        #expect(watch.look(at: [], time: 2).isEmpty)
        #expect(!watch.isWaiting)
    }

    @Test func aBurstSettlesTogether() {
        var watch = FolderWatch(existing: [entry("old.txt")])
        let burst = (1...200).map { entry("file \($0).txt") }
        _ = watch.look(at: [entry("old.txt")] + burst, time: 0)
        let taken = watch.look(at: [entry("old.txt")] + burst, time: 1)
        #expect(taken.count == 200)
        #expect(taken == taken.sorted())
    }

    @Test func aFolderIsTakenOnceItsOwnDateHoldsStill() {
        var watch = FolderWatch(existing: [])
        _ = watch.look(at: [entry("Album", size: nil, modified: 1)], time: 0)
        #expect(watch.look(at: [entry("Album", size: nil, modified: 2)], time: 1).isEmpty)
        #expect(watch.look(at: [entry("Album", size: nil, modified: 2)], time: 2) == ["Album"])
    }

    @Test func filesArrivingBeforeAMoveAreStillTakenAfterIt() {
        var before = FolderWatch(existing: [])
        _ = before.look(at: [entry("half.zip", size: 5)], time: 0)
        #expect(before.arrivingNames == ["half.zip"])
        // Watching starts again where the folder went: the listing holds the file, which would count as there already.
        var after = FolderWatch(existing: [entry("half.zip", size: 9), entry("old.txt")])
        after.expect(before.arrivingNames)
        _ = after.look(at: [entry("half.zip", size: 9), entry("old.txt")], time: 10)
        #expect(after.look(at: [entry("half.zip", size: 9), entry("old.txt")], time: 11) == ["half.zip"])
    }

    @Test func aRealFolderIsListed() throws {
        let scratch = try TemporaryDirectory()
        _ = try scratch.makeFile(named: "one.txt", contents: "abc")
        try FileManager.default.createDirectory(
            at: scratch.url.appendingPathComponent("Inner"), withIntermediateDirectories: true)
        let listing = try FolderWatch.listing(of: scratch.url).sorted { $0.name < $1.name }
        #expect(listing.map(\.name) == ["Inner", "one.txt"])
        #expect(listing[0].size == nil)
        #expect(listing[1].size == 3)
        #expect(listing.allSatisfy { $0.modified != nil })
        #expect(throws: (any Error).self) { try FolderWatch.listing(of: scratch.url.appendingPathComponent("gone")) }
    }
}
