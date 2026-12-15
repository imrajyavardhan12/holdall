import Foundation
import Testing
import os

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
    /// `startup-…` is on the startup disk.
    private func maker(hung: Set<String> = ["hung"], patience: Duration = .milliseconds(1500)) -> BookmarkMaker {
        let volume = { @Sendable (url: URL) in
            let name = String(url.lastPathComponent.prefix { $0 != "-" })
            return name == "startup" ? VolumeKey.startup : name
        }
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
        let maker = maker(patience: .seconds(2))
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
        let items = try (0..<20).map { try item("slow-\($0).txt") }
        let maker = BookmarkMaker(
            policy: .plain, storage: storage, patience: .seconds(1), beforeReading: { _ in usleep(100_000) })
        // Twice the patience in all, but never that long between two.
        #expect(await maker.bookmarks(for: items).count == items.count)
    }

    @Test func waitingBehindAnotherShelfsFilesIsNotGivingUp() async throws {
        let many = try (0..<20).map { try item("slow-\($0).txt") }
        let one = try item("slow-one.txt")
        let maker = BookmarkMaker(
            policy: .plain, storage: storage, patience: .seconds(1), volume: { _ in "slow" },
            beforeReading: { _ in usleep(100_000) })
        let first = Task { await maker.bookmarks(for: many) }
        try await waitUntil { BlockingIO.bookmarks.load.running == 1 }
        // Twice the patience before its turn comes.
        #expect(await maker.bookmarks(for: [one]).count == 1)
        #expect(await first.value.count == many.count)
    }

    @Test func askingForAFileBeingReadWaitsForIt() async throws {
        defer { hang.answer() }
        let maker = maker(patience: .seconds(20))
        let slow = try item("hung-a.txt")
        // Another shelf with the same file. The volume is tried again beside the first read after 5 s.
        let rounds = [slow, ShelfItem(url: slow.url, origin: .userFile)].map { item in
            Task { await maker.bookmarks(for: [item]) }
        }
        try await Task.sleep(for: .milliseconds(5500))
        #expect(hang.blocked == 1)
        hang.answer()
        for round in rounds { #expect(await round.value.count == 1) }
    }

    @Test func bookmarksAreHandedOverAsTheyAreMade() async throws {
        defer { hang.answer() }
        let stuck = try item("hung-a.txt")
        let local = try (0..<20).map { try item("local-\($0).txt") }
        let localIDs = Set(local.map(\.id))
        let received = OSAllocatedUnfairLock(initialState: Set<UUID>())
        let maker = maker(patience: .seconds(20))
        let round = Task {
            await maker.bookmarks(for: [stuck] + local) { made in received.withLock { $0.formUnion(made.keys) } }
        }
        try await waitUntil { received.withLock { $0 } == localIDs }
        hang.answer()
        #expect(await round.value.count == 21)
        #expect(received.withLock { $0.count } == 21)
    }

    @Test func filesOnTheStartupDiskNeverWaitForOtherVolumes() async throws {
        defer { hang.answer() }
        let volumes = (0..<BlockingIO.bookmarks.limit).map { "hung\($0)" }
        let maker = maker(hung: Set(volumes))
        let stuck = try volumes.map { try item("\($0)-a.txt") }
        let startup = try item("startup-a.txt")
        #expect(Set(await maker.bookmarks(for: stuck + [startup]).keys) == [startup.id])
        #expect(hang.blocked == volumes.count)
    }

    @Test func whatWasMadeWhileTheMainThreadWasBusyFollowsAtOnce() async throws {
        defer { hang.answer() }
        let stuck = try item("hung-a.txt")
        let first = try item("local-first.txt")
        let slow = try item("slow-second.txt")
        let received = OSAllocatedUnfairLock(initialState: (ids: Set<UUID>(), freeAt: ContinuousClock.now))
        let volume = { @Sendable (url: URL) in String(url.lastPathComponent.prefix { $0 != "-" }) }
        let maker = BookmarkMaker(
            policy: .plain, storage: storage, volume: volume,
            beforeReading: { [hang] in
                if volume($0) == "hung" { hang.pass() }
                if volume($0) == "slow" { usleep(300_000) }
            })
        let round = Task {
            await maker.bookmarks(for: [stuck, first, slow]) { made in
                // As a modal alert does, hold the main thread until the second file is read.
                if made[first.id] != nil { usleep(600_000) }
                received.withLock {
                    $0.ids.formUnion(made.keys)
                    if made[first.id] != nil { $0.freeAt = .now }
                }
            }
        }
        try await waitUntil { received.withLock { $0.ids.contains(slow.id) } }
        // Quit Anyway waits a second for it (`QuitFlow.Patience.handOver`).
        #expect(received.withLock { $0.freeAt }.duration(to: .now) < .milliseconds(700))
        hang.answer()
        _ = await round.value
    }

    @Test func aCancelledRoundStopsReading() async throws {
        let many = try (0..<40).map { try item("slow-\($0).txt") }
        let read = OSAllocatedUnfairLock(initialState: 0)
        let maker = BookmarkMaker(
            policy: .plain, storage: storage, volume: { _ in "slow" },
            beforeReading: { _ in
                read.withLock { $0 += 1 }
                usleep(50_000)
            })
        let round = Task { await maker.bookmarks(for: many) }
        try await waitUntil { read.withLock { $0 } > 0 }
        round.cancel()
        _ = await round.value
        #expect(await maker.bookmarks(for: [many[39]]).count == 1)
        #expect(read.withLock { $0 } < 10)
    }
}
