import Foundation
import Testing

@testable import ShelfCore

@Suite("FileTransfer")
struct FileTransferTests {
    let scratch: TemporaryDirectory
    let destination: URL

    init() throws {
        scratch = try TemporaryDirectory()
        destination = scratch.url.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    private func contents(of folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func text(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    /// A copy of a system tool: a Mach-O file.
    private func tool(named name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: url)
        return url
    }

    @Test func copiesNeverOverwrite() throws {
        let report = try scratch.makeFile(named: "Report.txt", contents: "new")
        try Data("old".utf8).write(to: destination.appendingPathComponent("Report.txt"))
        let outcomes = FileTransfer.transfer([report], to: destination, mode: .copy)
        #expect(outcomes == [.done(destination.appendingPathComponent("Report 2.txt"))])
        #expect(try text(destination.appendingPathComponent("Report.txt")) == "old")
        #expect(try text(destination.appendingPathComponent("Report 2.txt")) == "new")
        #expect(FileManager.default.fileExists(atPath: report.path))
    }

    @Test func movesLeaveNothingBehindAndNeverOverwrite() throws {
        let a = try scratch.makeFile(named: "a.txt", contents: "a")
        let b = try scratch.makeFile(named: "b.txt", contents: "b")
        try Data("old".utf8).write(to: destination.appendingPathComponent("b.txt"))
        let outcomes = FileTransfer.transfer([a, b], to: destination, mode: .move)
        #expect(
            outcomes == [
                .done(destination.appendingPathComponent("a.txt")),
                .done(destination.appendingPathComponent("b 2.txt")),
            ])
        #expect(try contents(of: destination) == ["a.txt", "b 2.txt", "b.txt"])
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(try text(destination.appendingPathComponent("b.txt")) == "old")
    }

    @Test func movingToTheFolderItIsInLeavesIt() throws {
        let file = destination.appendingPathComponent("here.txt")
        try Data("x".utf8).write(to: file)
        #expect(FileTransfer.transfer([file], to: destination, mode: .move) == [.done(file)])
        #expect(try contents(of: destination) == ["here.txt"])
    }

    @Test func programsAreSkipped() throws {
        let machO = try tool(named: "tool", in: scratch.url)
        let command = try scratch.makeFile(named: "run.command", contents: "#!/bin/sh\n")
        let app = scratch.url.appendingPathComponent("Tiny.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let outcomes = FileTransfer.transfer([machO, command, app], to: destination, mode: .move)
        #expect(outcomes == Array(repeating: .skipped(ActionAvailability.programReason), count: 3))
        #expect(try contents(of: destination).isEmpty)
        #expect(FileManager.default.fileExists(atPath: machO.path))
    }

    @Test func documentsThatAreFoldersArentPrograms() throws {
        let rtfd = scratch.url.appendingPathComponent("Letter.rtfd", isDirectory: true)
        try FileManager.default.createDirectory(at: rtfd, withIntermediateDirectories: true)
        try Data("{\\rtf1}".utf8).write(to: rtfd.appendingPathComponent("TXT.rtf"))
        let script = try scratch.makeFile(named: "build.sh", contents: "#!/bin/sh\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        #expect(!FileTransfer.isProgram(rtfd))
        // A script run from Terminal isn't stopped by Gatekeeper; only `.command` files open in Terminal by a click.
        #expect(!FileTransfer.isProgram(script))
        #expect(
            FileTransfer.transfer([rtfd, script], to: destination, mode: .copy).allSatisfy {
                if case .done = $0 { true } else { false }
            })
    }

    @Test func aFolderHoldingAToolIsMovedButNotCopied() throws {
        let folder = scratch.url.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("bin"), withIntermediateDirectories: true)
        _ = try tool(named: "tool", in: folder.appendingPathComponent("bin"))
        #expect(FileTransfer.programRefusal(for: folder, mode: .copy) != nil)
        #expect(FileTransfer.programRefusal(for: folder, mode: .move) == nil)
        let copied = FileTransfer.transfer([folder], to: destination, mode: .copy)
        guard case .skipped = copied.first else {
            Issue.record("Expected the folder to be skipped, got \(copied)")
            return
        }
        let moved = FileTransfer.transfer([folder], to: destination, mode: .move)
        #expect(moved.map(\.path) == [destination.appendingPathComponent("Project").path])
    }

    @Test func aFolderOfDocumentsIsCopied() throws {
        let folder = scratch.url.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("a.txt"))
        let copied = FileTransfer.transfer([folder], to: destination, mode: .copy)
        #expect(copied.map(\.path) == [destination.appendingPathComponent("Docs").path])
        #expect(try contents(of: destination.appendingPathComponent("Docs")) == ["a.txt"])
    }

    @Test func failuresSayWhyWithoutTheName() throws {
        let missing = scratch.url.appendingPathComponent("gone.txt")
        let outcomes = FileTransfer.transfer([missing], to: destination, mode: .move)
        #expect(outcomes == [.failed("It's no longer there")])
        let locked = scratch.url.appendingPathComponent("Locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let file = try scratch.makeFile(named: "f.txt")
        #expect(FileTransfer.transfer([file], to: locked, mode: .copy) == [.failed("Holdall can only read it")])
    }

    @Test func aFailedCopyLeavesNothingOfItsOwn() throws {
        let missing = scratch.url.appendingPathComponent("gone.txt")
        #expect(FileTransfer.transfer([missing], to: destination, mode: .copy) == [.failed("It's no longer there")])
        #expect(try contents(of: destination).isEmpty)
        let file = try scratch.makeFile(named: "f.txt")
        _ = FileTransfer.transfer([file], to: destination, mode: .copy)
        // No hidden copy left beside it.
        #expect(try contents(of: destination) == ["f.txt"])
    }

    @Test func volumesAreCompared() throws {
        #expect(FileTransfer.isOnSameVolume(scratch.url, destination))
        #expect(!FileTransfer.isOnSameVolume(scratch.url, URL(fileURLWithPath: "/nowhere/at/all")))
    }

    @Test func stoppingLeavesTheRestAlone() throws {
        let a = try scratch.makeFile(named: "a.txt")
        let outcomes = FileTransfer.transfer([a], to: destination, mode: .move, cancellation: Cancellation { true })
        #expect(outcomes == [.stopped])
        #expect(FileManager.default.fileExists(atPath: a.path))
    }

    @Test func trashReportsEachItem() throws {
        let a = try scratch.makeFile(named: "a.txt")
        let b = try scratch.makeFile(named: "b.txt")
        let bin = scratch.url.appendingPathComponent("Bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let outcomes = FileTransfer.trash([a, b]) { url in
            guard url == a else { throw CocoaError(.fileWriteNoPermission) }
            let target = bin.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        #expect(outcomes == [.done(bin.appendingPathComponent("a.txt")), .failed("Holdall can only read it")])
    }
}

@Suite("Archiver")
struct ArchiverTests {
    let scratch: TemporaryDirectory

    init() throws {
        scratch = try TemporaryDirectory()
    }

    private var staging: URL { scratch.url.appendingPathComponent("Staging") }

    /// What the archive holds, as Archive Utility would unpack it: `zipinfo` prints names it can't show as `?`.
    private func entries(of archive: URL) throws -> [String] {
        let unpacked = scratch.url.appendingPathComponent("Unpacked-\(UUID().uuidString)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, unpacked.path]
        try process.run()
        process.waitUntilExit()
        let paths = FileManager.default.enumerator(atPath: unpacked.path)?.allObjects as? [String] ?? []
        return paths.map { $0.precomposedStringWithCanonicalMapping }.sorted()
    }

    @Test func namesFollowFinder() {
        let one = URL(fileURLWithPath: "/a/Report.pdf")
        #expect(Archiver.archiveName(for: [one]) == "Report.pdf.zip")
        #expect(Archiver.archiveName(for: [URL(fileURLWithPath: "/a/Photos", isDirectory: true)]) == "Photos.zip")
        #expect(Archiver.archiveName(for: [one, one]) == "Archive.zip")
    }

    @Test func oneItemKeepsItsFolder() async throws {
        let folder = scratch.url.appendingPathComponent("Fotos ✓", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("fïlé.txt"))
        let archive = scratch.url.appendingPathComponent("out.zip")
        try await Archiver.archive([folder], to: archive, staging: staging)
        #expect(try entries(of: archive) == ["Fotos ✓", "Fotos ✓/fïlé.txt"])
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func severalItemsSitSideBySideUnderFreeNames() async throws {
        let one = try scratch.makeFile(named: "a.txt")
        let other = scratch.url.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let clash = other.appendingPathComponent("A.txt")
        try Data("y".utf8).write(to: clash)
        let archive = scratch.url.appendingPathComponent("Archive.zip")
        try await Archiver.archive([one, clash], to: archive, staging: staging)
        #expect(try entries(of: archive) == ["A 2.txt", "a.txt"])
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(FileManager.default.fileExists(atPath: one.path))
    }

    @Test func stoppingPartWayLeavesNothing() async throws {
        // A large sparse file takes `ditto` seconds to read and costs no disk.
        let big = scratch.url.appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 8_000_000_000)
        try handle.close()
        let archive = scratch.url.appendingPathComponent("big.zip")
        let staging = staging
        let task = Task { try await Archiver.archive([big], to: archive, staging: staging) }
        try await waitUntil("ditto never started writing") { FileManager.default.fileExists(atPath: archive.path) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }

    @Test func stoppingWhileCloningLeavesNoStagingFolder() async throws {
        let a = try scratch.makeFile(named: "a.txt")
        let big = scratch.url.appendingPathComponent("Big", isDirectory: true)
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        for number in 0..<4_000 {
            try Data("\(number)".utf8).write(to: big.appendingPathComponent("\(number).txt"))
        }
        let archive = scratch.url.appendingPathComponent("Archive.zip")
        let staging = staging
        let task = Task { try await Archiver.archive([a, big], to: archive, staging: staging) }
        try await waitUntil("staging never began") {
            FileManager.default.fileExists(atPath: staging.appendingPathComponent("a.txt").path)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        // Gone by the time it returned, not later.
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }

    @Test func stoppedBeforeStartingDoesNothing() async throws {
        let a = try scratch.makeFile(named: "a.txt")
        let b = try scratch.makeFile(named: "b.txt")
        let archive = scratch.url.appendingPathComponent("Archive.zip")
        let staging = staging
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await Archiver.archive([a, b], to: archive, staging: staging)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: archive.path))
        try await waitUntil("staging was left behind") { !FileManager.default.fileExists(atPath: staging.path) }
    }

    @Test func nothingToArchive() async {
        await #expect(throws: Archiver.Failure.nothingToArchive) {
            try await Archiver.archive([], to: scratch.url.appendingPathComponent("x.zip"), staging: staging)
        }
    }
}

@Suite("ActionText")
struct ActionTextTests {
    @Test func pathsOnePerLine() {
        let urls = [URL(fileURLWithPath: "/a/b c.txt"), URL(fileURLWithPath: "/d")]
        #expect(ActionText.paths(of: urls) == "/a/b c.txt\n/d")
    }

    @Test func textAndLinkAddresses() throws {
        let scratch = try TemporaryDirectory()
        let note = try scratch.makeFile(named: "note.txt", contents: "Hello")
        let storage = ItemStorage(rootDirectory: scratch.url)
        let link = try storage.writeWebLink(URL(string: "https://example.com/a")!)
        let picture = try scratch.makeFile(named: "p.png", contents: "")
        #expect(ActionText.text(of: [note, link, picture]) == "Hello\n\nhttps://example.com/a")
    }
}

@Suite("SavedFolderStore")
struct SavedFolderStoreTests {
    let scratch: TemporaryDirectory
    let storeURL: URL

    init() throws {
        scratch = try TemporaryDirectory()
        storeURL = scratch.url.appendingPathComponent("SavedFolders.json")
    }

    private func reloaded() throws -> SavedFolderStore {
        let store = SavedFolderStore(fileURL: storeURL)
        try store.load()
        return store
    }

    private func time(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    @Test func rememberedFoldersSurviveAReloadMostRecentFirst() throws {
        let store = SavedFolderStore(fileURL: storeURL)
        try store.remember(bookmark: Data("a".utf8), name: "Desktop", path: "/u/Desktop", at: time(1))
        let projects = try store.remember(bookmark: Data("b".utf8), name: "Projects", path: "/u/Projects", at: time(2))
        #expect(try reloaded().folders.map(\.name) == ["Projects", "Desktop"])
        #expect(try reloaded().folder(id: projects.id) == projects)
    }

    @Test func choosingAFolderAgainRenewsIt() throws {
        let store = SavedFolderStore(fileURL: storeURL)
        let first = try store.remember(bookmark: Data("a".utf8), name: "Desktop", path: "/u/Desktop", at: time(1))
        try store.remember(bookmark: Data("b".utf8), name: "Projects", path: "/u/Projects", at: time(2))
        let again = try store.remember(bookmark: Data("c".utf8), name: "Desktop", path: "/u/Desktop", at: time(3))
        #expect(again.id == first.id)
        #expect(try reloaded().folders.map(\.name) == ["Desktop", "Projects"])
        #expect(try reloaded().folders.first?.bookmark == Data("c".utf8))
    }

    @Test func usingOneMovesItToTheFront() throws {
        let store = SavedFolderStore(fileURL: storeURL)
        let desktop = try store.remember(bookmark: Data(), name: "Desktop", path: "/u/Desktop", at: time(1))
        try store.remember(bookmark: Data(), name: "Projects", path: "/u/Projects", at: time(2))
        try store.used(id: desktop.id, at: time(3), bookmark: Data("fresh".utf8))
        #expect(try reloaded().folders.map(\.name) == ["Desktop", "Projects"])
        #expect(try reloaded().folders.first?.bookmark == Data("fresh".utf8))
    }

    @Test func pastTheLimitTheLeastRecentlyUsedIsForgotten() throws {
        let store = SavedFolderStore(fileURL: storeURL)
        for number in 0...SavedFolderStore.limit {
            try store.remember(bookmark: Data(), name: "F\(number)", path: "/f/\(number)", at: time(Double(number)))
        }
        let names = try reloaded().folders.map(\.name)
        #expect(names.count == SavedFolderStore.limit)
        #expect(!names.contains("F0"))
        #expect(names.first == "F\(SavedFolderStore.limit)")
    }

    @Test func removingForgetsIt() throws {
        let store = SavedFolderStore(fileURL: storeURL)
        let a = try store.remember(bookmark: Data(), name: "A", path: "/a", at: time(1))
        try store.remember(bookmark: Data(), name: "B", path: "/b", at: time(2))
        try store.remove(id: a.id)
        #expect(try reloaded().folders.map(\.name) == ["B"])
    }

    @Test func aLaterVersionIsRefusedAndLeftAlone() throws {
        let later = Data(#"{"version": 2, "folders": []}"#.utf8)
        try later.write(to: storeURL)
        #expect(throws: SavedFolderStore.StoreError.unsupportedVersion(2)) { try reloaded() }
        #expect(try Data(contentsOf: storeURL) == later)
    }
}

extension FileTransfer.Outcome {
    /// Where a done item is, as a path: a folder's URL may or may not end in a slash.
    fileprivate var path: String? {
        if case .done(let url) = self { url?.path } else { nil }
    }
}
