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
        #expect(!watch.isWaiting)
        // Once only.
        #expect(watch.look(at: [entry("new.pdf")], time: 5).isEmpty)
    }

    @Test func onlyUnreadableFilesAreRetriedAfterSettling() {
        var watch = FolderWatch(existing: [])
        let files = [entry("ready.txt"), entry("ignored.jpg"), entry("waiting.txt")]
        _ = watch.look(at: files, time: 0)
        let taken = watch.look(at: files, time: 1) { name in
            name == "waiting.txt" ? nil : name.hasSuffix(".txt")
        }
        #expect(taken == ["ready.txt"])
        #expect(watch.isWaiting)
        #expect(watch.look(at: files, time: 2) == ["waiting.txt"])
        #expect(!watch.isWaiting)
    }

    @Test func persistentMetadataFailureBacksOffWithoutDelayingANewArrival() {
        var watch = FolderWatch(existing: [])
        let waiting = entry("waiting.txt")
        _ = watch.look(at: [waiting], time: 0)
        _ = watch.look(at: [waiting], time: 1) { _ in nil }
        #expect(watch.nextLookDelay(at: 1) == .seconds(1))
        _ = watch.look(at: [waiting], time: 10) { _ in nil }
        #expect(watch.nextLookDelay(at: 10) == .seconds(60))

        let both = [waiting, entry("new.txt")]
        _ = watch.look(at: both, time: 11) { _ in nil }
        #expect(watch.nextLookDelay(at: 11) == .seconds(1))
        #expect(watch.look(at: both, time: 12) == ["new.txt", "waiting.txt"])
        #expect(watch.nextLookDelay(at: 12) == nil)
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
