import Foundation
import Testing

@testable import ShelfCore

// Serialized: these tests park the threads of the lanes bookmarks are made on.
@Suite("BookmarkMaker", .serialized)
struct BookmarkMakerTests {
    private let scratch: TemporaryDirectory
    private let storage: ItemStorage
    private let hang = VolumeReadsTests.Hang()

    init() throws {
        scratch = try TemporaryDirectory()
        storage = ItemStorage(rootDirectory: scratch.url.appendingPathComponent("Items"))
    }

    /// Files named `<volume>-…` are on a volume of that name, and those on `hung` ones wait until `hang` answers.
    private func maker(hung: Set<String> = ["hung"], patience: Duration = .milliseconds(400)) -> BookmarkMaker {
        let volume = { @Sendable (url: URL) in String(url.lastPathComponent.prefix { $0 != "-" }) }
        return BookmarkMaker(
            policy: .plain, storage: storage, patience: patience, volume: volume,
            beforeReading: { [hang] in if hung.contains(volume($0)) { hang.pass() } })
    }

    private func item(_ name: String) throws -> ShelfItem {
        ShelfItem(url: try scratch.makeFile(named: name), origin: .userFile)
    }

    @Test func aFileThatDoesNotAnswerIsTheOnlyOneLeftOut() async throws {
        defer { hang.answer() }
        let stuck = try item("hung-a.txt")
        let gone = ShelfItem(url: scratch.url.appendingPathComponent("local-gone.txt"), origin: .userFile)
        let local = try (0..<150).map { try item("local-\($0).txt") }
        let made = await maker().bookmarks(for: [stuck, gone] + local)
        #expect(Set(made.keys) == Set(local.map(\.id)))
        #expect(made[local[0].id]?.isCurrent(for: local[0]) == true)
    }

    @Test func askingAgainForAStuckFileTakesNoMoreThreads() async throws {
        defer { hang.answer() }
        let maker = maker(patience: .seconds(4))
        let stuck = try item("hung-a.txt")
        // Past the 3 s after which the volume is tried again beside the stuck call.
        for _ in 0..<3 { #expect(await maker.bookmarks(for: [stuck]).isEmpty) }
        #expect(hang.blocked == 1)

        hang.answer()
        try await waitUntil { BlockingIO.bookmarks.load.running == 0 }
        #expect(await maker.bookmarks(for: [stuck]).count == 1)
    }

    @Test func holdallsOwnFilesAreBookmarkedWhileEveryOtherReadIsStuck() async throws {
        defer { hang.answer() }
        let volumes = (0..<BlockingIO.bookmarks.limit).map { "hung\($0)" }
        let maker = maker(hung: Set(volumes))
        let stuck = try volumes.map { try item("\($0)-a.txt") }
        let own = ShelfItem(url: try storage.writeText("the only copy"), origin: .materialized)
        #expect(Set(await maker.bookmarks(for: stuck + [own]).keys) == [own.id])
        #expect(hang.blocked == volumes.count)
        #expect(await maker.bookmarks(for: [own]).count == 1)
    }

    @Test func aSlowVolumeGetsTheTimeItsFilesNeed() async throws {
        let items = try (0..<8).map { try item("slow-\($0).txt") }
        let maker = BookmarkMaker(
            policy: .plain, storage: storage, patience: .milliseconds(400), beforeReading: { _ in usleep(100_000) })
        // Twice the patience in all, but never that long between two.
        #expect(await maker.bookmarks(for: items).count == items.count)
    }
}
