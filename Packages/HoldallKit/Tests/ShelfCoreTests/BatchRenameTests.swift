import Foundation
import ShelfCore
import Testing

@Suite("BatchRename")
struct BatchRenameTests {
    @Test("Replace text updates stems while keeping extensions and hidden link extensions")
    func replaceText() {
        let inputs = [
            BatchRename.Input(fileName: "IMG_001.png", directoryPath: "/items/1"),
            BatchRename.Input(fileName: "img_002.png", directoryPath: "/items/2"),
            BatchRename.Input(fileName: "report.v1.pdf", directoryPath: "/items/3"),
            BatchRename.Input(fileName: "IMG Guide.webloc", displayName: "IMG Guide", directoryPath: "/items/4"),
        ]

        let plan = BatchRename.plan(for: inputs, rule: .replace(find: "img", with: "Photo", caseSensitive: false))
        #expect(plan.canApply)
        #expect(plan.changedCount == 3)
        #expect(plan.invalidCount == 0)
        #expect(plan.entries[0].status == .rename(to: "Photo_001.png", displayName: "Photo_001.png"))
        #expect(plan.entries[1].status == .rename(to: "Photo_002.png", displayName: "Photo_002.png"))
        #expect(plan.entries[2].status == .unchanged)
        #expect(plan.entries[3].status == .rename(to: "Photo Guide.webloc", displayName: "Photo Guide"))

        let caseSensitive = BatchRename.plan(
            for: inputs, rule: .replace(find: "img", with: "Photo", caseSensitive: true))
        #expect(caseSensitive.changedCount == 1)
        #expect(caseSensitive.entries[0].status == .unchanged)
        #expect(caseSensitive.entries[1].status == .rename(to: "Photo_002.png", displayName: "Photo_002.png"))
    }

    @Test("Replace text with empty find is a no-op")
    func emptyFindIsUnchanged() {
        let inputs = [
            BatchRename.Input(fileName: "a.txt", directoryPath: "/1"),
            BatchRename.Input(fileName: "b.txt", directoryPath: "/2"),
        ]
        let plan = BatchRename.plan(for: inputs, rule: .replace(find: "", with: "x"))
        #expect(!plan.canApply)
        #expect(plan.changedCount == 0)
        #expect(plan.invalidCount == 0)
    }

    @Test("Add text inserts prefix or suffix before the extension")
    func addText() {
        let inputs = [
            BatchRename.Input(fileName: "photo.jpg", directoryPath: "/1"),
            BatchRename.Input(fileName: "README", directoryPath: "/2"),
        ]

        let prefix = BatchRename.plan(for: inputs, rule: .addText("2026-", position: .beforeName))
        #expect(prefix.entries[0].status == .rename(to: "2026-photo.jpg", displayName: "2026-photo.jpg"))
        #expect(prefix.entries[1].status == .rename(to: "2026-README", displayName: "2026-README"))

        let suffix = BatchRename.plan(for: inputs, rule: .addText(" (final)", position: .afterName))
        #expect(suffix.entries[0].status == .rename(to: "photo (final).jpg", displayName: "photo (final).jpg"))
        #expect(suffix.entries[1].status == .rename(to: "README (final)", displayName: "README (final)"))
    }

    @Test("Format numbers sequentially with lexical zero-padding")
    func formatSequential() {
        let inputs = (0..<12).map { BatchRename.Input(fileName: "clip\($0).png", directoryPath: "/\($0)") }
        let plan = BatchRename.plan(for: inputs, rule: .format(baseName: "Trip", startNumber: 1))
        #expect(plan.canApply)
        #expect(plan.changedCount == 12)
        #expect(plan.entries[0].status == .rename(to: "Trip 01.png", displayName: "Trip 01.png"))
        #expect(plan.entries[9].status == .rename(to: "Trip 10.png", displayName: "Trip 10.png"))
        #expect(plan.entries[11].status == .rename(to: "Trip 12.png", displayName: "Trip 12.png"))

        let hundreds = (0..<100).map { BatchRename.Input(fileName: "f\($0).txt", directoryPath: "/\($0)") }
        let padded3 = BatchRename.plan(for: hundreds, rule: .format(baseName: "Shot", startNumber: 1))
        #expect(padded3.entries[0].status == .rename(to: "Shot 001.txt", displayName: "Shot 001.txt"))
        #expect(padded3.entries[99].status == .rename(to: "Shot 100.txt", displayName: "Shot 100.txt"))

        let noBase = BatchRename.plan(
            for: [BatchRename.Input(fileName: "a.png", directoryPath: "/1")],
            rule: .format(baseName: "   ", startNumber: 5))
        #expect(noBase.entries[0].status == .rename(to: "05.png", displayName: "05.png"))
    }

    @Test("Rejects empty, hidden, invalid character, and overly long names")
    func validationErrors() {
        let one = [BatchRename.Input(fileName: "draft.txt", directoryPath: "/1")]

        let emptied = BatchRename.plan(for: one, rule: .replace(find: "draft", with: ""))
        #expect(!emptied.canApply)
        #expect(emptied.entries[0].status == .invalid(.empty))

        let hidden = BatchRename.plan(for: one, rule: .addText(".", position: .beforeName))
        #expect(hidden.entries[0].status == .invalid(.hidden))

        let slash = BatchRename.plan(for: one, rule: .addText("a/b", position: .afterName))
        #expect(slash.entries[0].status == .invalid(.invalidCharacter))

        let tooLong = BatchRename.plan(
            for: one, rule: .addText(String(repeating: "x", count: 255), position: .beforeName))
        #expect(tooLong.entries[0].status == .invalid(.tooLong))
    }

    @Test("Flags intra-batch collisions in the same directory but allows distinct Holdall directories")
    func collisions() {
        let sameDir = [
            BatchRename.Input(fileName: "a.txt", directoryPath: "/shared"),
            BatchRename.Input(fileName: "b.txt", directoryPath: "/shared"),
        ]
        // Renaming a.txt -> b.txt while b.txt stays unchanged collides in the same folder.
        let collideWithUnchanged = BatchRename.plan(for: sameDir, rule: .replace(find: "a", with: "b"))
        #expect(!collideWithUnchanged.canApply)
        #expect(collideWithUnchanged.entries[0].status == .invalid(.nameTaken))
        #expect(collideWithUnchanged.entries[1].status == .unchanged)

        // Two items in distinct UUID directories are independent on disk.
        let distinctDirs = [
            BatchRename.Input(fileName: "a.txt", directoryPath: "/items/uuid-1"),
            BatchRename.Input(fileName: "b.txt", directoryPath: "/items/uuid-2"),
        ]
        let ok = BatchRename.plan(for: distinctDirs, rule: .replace(find: "a", with: "b"))
        #expect(ok.canApply)
        #expect(ok.entries[0].status == .rename(to: "b.txt", displayName: "b.txt"))
        #expect(ok.entries[1].status == .unchanged)

        // Swapping names in the same folder produces distinct target names and is allowed.
        let swapInputs = [
            BatchRename.Input(fileName: "one.txt", directoryPath: "/shared"),
            BatchRename.Input(fileName: "two.txt", directoryPath: "/shared"),
        ]
        let swap = BatchRename.plan(for: swapInputs, rule: .format(baseName: "item", startNumber: 1))
        #expect(swap.canApply)
        #expect(swap.changedCount == 2)
    }

    @Test("ItemStorage.batchRename handles distinct folders, same-folder swaps, and rejects unowned files")
    func storageBatchRename() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoldallBatchRename-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = ItemStorage(rootDirectory: root.appendingPathComponent("Items", isDirectory: true))
        let owned1 = try storage.store(Data("one".utf8), named: "clip_1.txt")
        let owned2 = try storage.store(Data("two".utf8), named: "clip_2.txt")
        let unowned = root.appendingPathComponent("user.txt")
        try Data("user".utf8).write(to: unowned)

        // Distinct Holdall directories + unowned rejection.
        let basic = storage.batchRename([
            (owned1, "Note 01.txt"),
            (owned2, "Note 02.txt"),
            (unowned, "Nope.txt"),
        ])
        #expect((try? basic[0].get().lastPathComponent) == "Note 01.txt")
        #expect((try? basic[1].get().lastPathComponent) == "Note 02.txt")
        if case .failure(let error) = basic[2] {
            #expect(error as? FileRename.Failure == .notOwned)
        } else {
            Issue.record("Expected .notOwned for unowned file")
        }

        // Same-folder swap (e.g. multi-file promise in one UUID directory).
        let sharedDir = try storage.makeItemDirectory()
        let a = sharedDir.appendingPathComponent("a.txt")
        let b = sharedDir.appendingPathComponent("b.txt")
        try Data("A".utf8).write(to: a)
        try Data("B".utf8).write(to: b)

        let swapped = storage.batchRename([
            (a, "b.txt"),
            (b, "a.txt"),
        ])
        let newA = try swapped[0].get()
        let newB = try swapped[1].get()
        #expect(newA.lastPathComponent == "b.txt")
        #expect(newB.lastPathComponent == "a.txt")
        #expect(try String(contentsOf: newA, encoding: .utf8) == "A")
        #expect(try String(contentsOf: newB, encoding: .utf8) == "B")

        // Blocked chain (a -> b, b -> c while unrelated c already exists): neither moves, no temp files left behind.
        let chainDir = try storage.makeItemDirectory()
        let ca = chainDir.appendingPathComponent("a.txt")
        let cb = chainDir.appendingPathComponent("b.txt")
        let cc = chainDir.appendingPathComponent("c.txt")
        try Data("A".utf8).write(to: ca)
        try Data("B".utf8).write(to: cb)
        try Data("C".utf8).write(to: cc)

        let blocked = storage.batchRename([
            (ca, "b.txt"),
            (cb, "c.txt"),
        ])
        for result in blocked {
            if case .failure(let error) = result {
                #expect(error as? FileRename.Failure == .nameTaken)
            } else {
                Issue.record("Expected blocked chain entry to fail with .nameTaken")
            }
        }
        let remainingNames = try FileManager.default.contentsOfDirectory(atPath: chainDir.path).sorted()
        #expect(remainingNames == ["a.txt", "b.txt", "c.txt"])
        #expect(try String(contentsOf: ca, encoding: .utf8) == "A")
        #expect(try String(contentsOf: cb, encoding: .utf8) == "B")
        #expect(try String(contentsOf: cc, encoding: .utf8) == "C")
    }
}
