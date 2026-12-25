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

    /// Whether the scratch volume tells names apart by case alone (case-sensitive APFS).
    private func isCaseSensitive() throws -> Bool {
        try scratch.url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
            == true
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
        // The same folder spelled in other case: still where it is, not renamed to "here 2.txt".
        guard try !isCaseSensitive() else { return }
        let shouted = scratch.url.appendingPathComponent("DESTINATION", isDirectory: true)
        #expect(FileTransfer.transfer([file], to: shouted, mode: .move) == [.done(file)])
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

    @Test func aFolderNeverGoesInsideItself() throws {
        let folder = scratch.url.appendingPathComponent("Projects", isDirectory: true)
        let inner = folder.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let reason = FileTransfer.Outcome.skipped("A folder can't go inside itself")
        #expect(FileTransfer.transfer([folder], to: inner, mode: .copy) == [reason])
        #expect(FileTransfer.transfer([folder], to: folder, mode: .copy) == [reason])
        #expect(FileTransfer.transfer([folder], to: inner, mode: .move) == [reason])
        #expect(try contents(of: inner).isEmpty)
        // A sibling whose name starts the same is not inside it.
        let sibling = scratch.url.appendingPathComponent("Projects 2", isDirectory: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        #expect(!FileTransfer.isInside(sibling, folder))
        // The same folder spelled in other case is still the folder (where the volume ignores case).
        if try !isCaseSensitive() {
            let shouted = scratch.url.appendingPathComponent("PROJECTS/ARCHIVE", isDirectory: true)
            #expect(FileTransfer.isInside(shouted, folder))
        }
        // A link to the folder is moved as a link: into the folder is fine.
        let link = scratch.url.appendingPathComponent("Projects link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(!FileTransfer.isInside(folder, link))
        #expect(
            FileTransfer.transfer([link], to: folder, mode: .move).map(\.path) == [
                folder.appendingPathComponent("Projects link").path
            ])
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

    /// Archives `items` and stops once `hasBegun`, returning when the work has ended. A machine that stalls can finish
    /// the archive before the stop lands, which shows nothing about stopping: that attempt is made again.
    private func stopPartWay(_ items: [URL], to archive: URL, once hasBegun: () -> Bool) async throws {
        let staging = staging
        for _ in 0..<3 {
            let task = Task { try await Archiver.archive(items, to: archive, staging: staging) }
            try await waitUntil(before: .now + .seconds(60), "archiving never began") {
                hasBegun() || FileManager.default.fileExists(atPath: archive.path)
            }
            task.cancel()
            switch await task.result {
            case .failure(let error):
                #expect(error is CancellationError)
                return
            case .success:
                try FileManager.default.removeItem(at: archive)
            }
        }
        Issue.record("The archive was finished every time, though it was stopped")
    }

    @Test func stoppingPartWayLeavesNothing() async throws {
        // A large sparse file takes `ditto` seconds to read and costs no disk.
        let big = scratch.url.appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 8_000_000_000)
        try handle.close()
        let archive = scratch.url.appendingPathComponent("big.zip")
        try await stopPartWay([big], to: archive) { FileManager.default.fileExists(atPath: archive.path) }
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
        try await stopPartWay([a, big], to: archive) {
            FileManager.default.fileExists(atPath: staging.appendingPathComponent("a.txt").path)
        }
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
        #expect(
            ActionText.text(of: [note, link, picture]) == .init(text: "Hello\n\nhttps://example.com/a", isCut: false))
    }

    @Test func otherEncodingsAndCutCharacters() throws {
        let scratch = try TemporaryDirectory()
        let utf16 = scratch.url.appendingPathComponent("utf16.txt")
        try "Grüße".data(using: .utf16)!.write(to: utf16)
        #expect(ActionText.text(of: [utf16]).text == "Grüße")
        // Latin-1 and Windows Latin-1, ending in an accented letter: kept whole.
        #expect(ActionText.decoded(Data([0x63, 0x61, 0x66, 0xE9])) == "café")
        #expect(ActionText.decoded(Data([0x93, 0x48, 0x69, 0x94])) == "“Hi”")
        // UTF-8 with one stray byte stays UTF-8.
        var stray = Data("naïve ok ".utf8)
        stray.append(0xFF)
        stray.append(contentsOf: Data(" résumé".utf8))
        #expect(ActionText.decoded(stray) == "naïve ok \u{FFFD} résumé")
        // UTF-16 without a byte-order mark, both ways round.
        #expect(ActionText.decoded(Data([0x48, 0x00, 0x69, 0x00])) == "Hi")
        #expect(ActionText.decoded(Data([0x00, 0x48, 0x00, 0x69])) == "Hi")
        // A read cut inside a character: UTF-8 drops the half character, only when cut.
        #expect(ActionText.decoded(Data("abé".utf8).dropLast(), wasCut: true) == "ab")
        // UTF-16 cut between the halves of a surrogate pair, or on an odd byte.
        var emoji = Data([0xFF, 0xFE])
        emoji.append("a😀".data(using: .utf16LittleEndian)!)
        #expect(ActionText.decoded(emoji.dropLast(2), wasCut: true) == "a")
        #expect(ActionText.decoded(emoji.dropLast(1), wasCut: true).hasPrefix("a"))
        #expect(ActionText.decoded(Data("\u{FFFD}x".utf8)) == "\u{FFFD}x")
        // Windows Latin 1 where "ß“" happens to look like one UTF-8 character: the rest of the file outvotes it.
        #expect(ActionText.decoded(Data([0x47, 0x72, 0x75, 0xDF, 0x93, 0x20, 0x66, 0xFC, 0x72])) == "Gruß“ für")
        // UTF-32 with its mark, both ways round.
        #expect(ActionText.decoded("Hi".data(using: .utf32)!) == "Hi")
        var bigEndian = Data([0x00, 0x00, 0xFE, 0xFF])
        bigEndian.append("Hi".data(using: .utf32BigEndian)!)
        #expect(ActionText.decoded(bigEndian) == "Hi")
        // UTF-16 whose first character is U+0000 begins like UTF-32's mark; it isn't UTF-32, so it's read as UTF-16.
        #expect(ActionText.decoded(Data([0xFF, 0xFE, 0x00, 0x00, 0x41, 0x00, 0x42, 0x00])) == "\u{0}AB")
        // UTF-8 with a stray byte, cut inside its last character: the half character goes, no � at the end.
        var strayCut = Data("naïve ok ".utf8)
        strayCut.append(0xFF)
        strayCut.append(contentsOf: Data(" résumé é".utf8).dropLast())
        #expect(ActionText.decoded(strayCut, wasCut: true) == "naïve ok \u{FFFD} résumé ")
    }

    @Test func onlyWellFormedSequencesCountAsUTF8() {
        // Overlong forms, surrogates and code points past U+10FFFF aren't UTF-8, though their bytes look like it.
        for bytes: [UInt8] in [
            [0xE0, 0x80, 0x84], [0xED, 0xA0, 0x80], [0xF0, 0x80, 0x80, 0x80], [0xF4, 0x90, 0x80, 0x80],
        ] {
            #expect(ActionText.utf8Evidence(bytes).valid == 0, "\(bytes)")
        }
        for bytes: [UInt8] in [
            [0xC3, 0xA9], [0xE0, 0xA0, 0x80], [0xED, 0x9F, 0xBF], [0xF0, 0x90, 0x80, 0x80], [0xF4, 0x8F, 0xBF, 0xBF],
        ] {
            #expect(ActionText.utf8Evidence(bytes) == (valid: 1, invalid: 0), "\(bytes)")
        }
    }

    @Test func aFullBudgetCutsOnlyWhatHasText() throws {
        let scratch = try TemporaryDirectory()
        let exact = scratch.url.appendingPathComponent("exact.txt")
        try Data(repeating: 0x61, count: ActionText.textLimit).write(to: exact)
        let empty = try scratch.makeFile(named: "empty.txt", contents: "")
        let missing = scratch.url.appendingPathComponent("missing.txt")
        let filling = Array(repeating: exact, count: ActionText.totalLimit / ActionText.textLimit)
        // The budget is spent to the byte, nothing cut; an empty file and one that's gone have nothing to leave out.
        #expect(!ActionText.text(of: filling + [empty, missing]).isCut)
        #expect(ActionText.text(of: filling + [exact]).isCut)

        // With three bytes left, the cut falls just after the UTF-8 mark, before any text.
        let almost = scratch.url.appendingPathComponent("almost.txt")
        try Data(repeating: 65, count: ActionText.textLimit - 3).write(to: almost)
        let marked = try scratch.makeFile(named: "marked.txt", contents: "\u{FEFF}Hello")
        let cut = ActionText.text(of: filling.dropLast() + [almost, marked])
        #expect(cut.isCut)
        #expect(!cut.text.contains("\u{FEFF}"))
    }

    @Test func limitsCutFilesButNeverLinks() throws {
        let scratch = try TemporaryDirectory()
        let big = scratch.url.appendingPathComponent("big.txt")
        try Data(repeating: 0x61, count: ActionText.textLimit + 10).write(to: big)
        let storage = ItemStorage(rootDirectory: scratch.url)
        let link = try storage.writeWebLink(URL(string: "https://example.com/b")!)
        let copied = ActionText.text(of: [big, link])
        #expect(copied.isCut)
        #expect(copied.text.hasSuffix("\n\nhttps://example.com/b"))
        #expect(copied.text.count == ActionText.textLimit + "\n\nhttps://example.com/b".count)
        // Enough big files to pass the total: the last ones are left out, the link still comes.
        let many = Array(repeating: big, count: ActionText.totalLimit / ActionText.textLimit + 1)
        let all = ActionText.text(of: many + [link])
        #expect(all.isCut && all.text.hasSuffix("https://example.com/b"))
        let stopped = ActionText.text(of: [big, link], cancellation: Cancellation { true })
        #expect(stopped == .init(text: "", isCut: false))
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
}

extension FileTransfer.Outcome {
    /// Where a done item is, as a path: a folder's URL may or may not end in a slash.
    fileprivate var path: String? {
        if case .done(let url) = self { url?.path } else { nil }
    }
}
