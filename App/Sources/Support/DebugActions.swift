#if DEBUG
    import AppKit
    import ImageIO
    import PDFKit
    import ShelfCore
    import UniformTypeIdentifiers

    /// QA hook, Debug builds only: puts files from a scratch folder in the app's own storage on a shelf, saves a
    /// folder there as a destination (which needs no consent), and runs every file action through the shelf's
    /// runner and palette, then logs `Actions check ok` or `UNEXPECTED` lines (ADR 0021): what the clipboard, the
    /// disk and the shelf hold afterwards.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugActions YES
    ///
    /// Move to Trash goes to a folder of the check's own, not the user's Trash. The clipboard is put back afterwards.
    @MainActor
    enum DebugActions {
        static let argumentKey = "HoldallDebugActions"

        static func performIfRequested(savedFolders: SavedFolders, coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey) else { return }
            Task { @MainActor in
                await Run(savedFolders: savedFolders, coordinator: coordinator).perform()
                Log.app.notice("Actions check done")
            }
        }

        @MainActor
        private struct Run {
            let savedFolders: SavedFolders
            let coordinator: ShelfCoordinator
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(
                "ActionsCheck-\(UUID().uuidString)")
            var destination: URL { root.appendingPathComponent("Destination") }
            var bin: URL { root.appendingPathComponent("Bin") }

            func check(_ what: String, _ passed: Bool, _ detail: String) {
                Log.app.notice(
                    "Actions check \(passed ? "ok" : "UNEXPECTED", privacy: .public) \(what, privacy: .public): \(detail, privacy: .public)"
                )
            }

            func wait(seconds: Double, until done: () -> Bool) async -> Bool {
                for _ in 0..<Int(seconds * 20) {
                    if done() { return true }
                    try? await Task.sleep(for: .seconds(0.05))
                }
                return done()
            }

            func contents(of folder: URL) -> [String] {
                ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
            }

            func targets(_ shelf: ShelfController, named names: [String]) -> [ActionRunner.Target] {
                names.compactMap { name in
                    shelf.items.first { $0.url.lastPathComponent == name }.map {
                        ActionRunner.Target(url: $0.url, item: $0)
                    }
                }
            }

            /// Runs `action` on the named items and waits for it to end.
            func run(_ action: ShelfAction, on names: [String], of shelf: ShelfController) async {
                shelf.debugActions.run(action, on: targets(shelf, named: names))
                _ = await wait(seconds: 60) { !shelf.debugActions.isRunning }
            }

            func makeFixtures() throws {
                let fileManager = FileManager.default
                for folder in [root, destination, bin, root.appendingPathComponent("Docs")] {
                    try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                try Data("alpha".utf8).write(to: root.appendingPathComponent("a.txt"))
                try Data("beta".utf8).write(to: root.appendingPathComponent("b.txt"))
                try Data("x".utf8).write(to: root.appendingPathComponent("Docs/inside.txt"))
                try Data("old".utf8).write(to: destination.appendingPathComponent("a.txt"))
                try fileManager.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: root.appendingPathComponent("tool"))
                // Sparse: `ditto` takes seconds over it, the disk nothing.
                let big = root.appendingPathComponent("big.bin")
                fileManager.createFile(atPath: big.path, contents: nil)
                let handle = try FileHandle(forWritingTo: big)
                try handle.truncate(atOffset: 8_000_000_000)
                try handle.close()
            }

            func perform() async {
                let clipboard = DebugClipboard.save()
                defer { clipboard.restore() }
                let realTrash = ActionRunner.trash
                defer { ActionRunner.trash = realTrash }
                let bin = bin
                ActionRunner.trash = { url in
                    let target = bin.appendingPathComponent(url.lastPathComponent)
                    try FileManager.default.moveItem(at: url, to: target)
                    return target
                }
                do {
                    try makeFixtures()
                } catch {
                    check("fixtures", false, error.localizedDescription)
                    return
                }
                defer { try? FileManager.default.removeItem(at: root) }
                guard let saved = await savedFolders.debugSave(destination, named: "Check Destination") else {
                    check("saving a folder", false, "it couldn't be saved")
                    return
                }
                defer { savedFolders.remove(saved) }

                let names = ["a.txt", "b.txt", "Docs", "tool", "big.bin"]
                let shelf = coordinator.openShelf(
                    holding: .files(names.map { root.appendingPathComponent($0) }), at: nil)
                shelf.ingest(.text("Hello palette"))
                let arrived = await wait(seconds: 5) { shelf.items.count == names.count + 1 }
                check("the shelf holds the files and a text", arrived, "\(shelf.items.count) item(s)")
                guard let textName = shelf.items.first(where: { $0.origin == .materialized })?.url.lastPathComponent
                else { return }

                await checkChoices(shelf, saved: saved)
                await checkPalette(shelf)
                await checkClipboard(shelf, textName: textName)
                await checkCompress(shelf)
                await checkTransfers(shelf, saved: saved)
                await checkImageAndPDFActions()

                shelf.collapse()
                shelf.close()
            }

            func checkChoices(_ shelf: ShelfController, saved: UUID) async {
                let all = shelf.items.map { ActionRunner.Target(url: $0.url, item: $0) }
                let titles = shelf.debugActions.choices(for: all).map(\.title)
                let expected = ["Copy Path", "Copy Text", "Compress", "Copy to “Check Destination”", "Move to Trash"]
                check(
                    "every item: offered", expected.allSatisfy(titles.contains) && !titles.contains("Rename"),
                    titles.joined(separator: " | "))
                let one = shelf.debugActions.choices(for: targets(shelf, named: ["a.txt"]))
                let rename = one.first { $0.action == .rename }
                check(
                    "a user's file: rename dimmed with why", rename?.refusal == ActionAvailability.renameReason,
                    rename?.refusal ?? "not offered")
                let pictures = shelf.debugActions.choices(for: targets(shelf, named: ["tool"]))
                check(
                    "no text: Copy Text hidden", !pictures.contains { $0.action == .copyText },
                    pictures.map(\.title).joined(separator: " | "))
            }

            func checkPalette(_ shelf: ShelfController) async {
                shelf.showActions()
                guard let palette = shelf.debugItemList.debugPalette else {
                    check("⌘K opens the palette", false, "no palette")
                    return
                }
                check(
                    "⌘K opens the list and the palette", shelf.isExpanded && shelf.debugItemList.isShowingActions,
                    "expanded \(shelf.isExpanded), \(palette.debugTitles.count) action(s)")
                palette.debugType("zip")
                check(
                    "typing finds by keyword", palette.debugTitles == ["Compress"],
                    palette.debugTitles.joined(separator: " | "))
                palette.debugType("cp")
                check(
                    "typing finds by initials", palette.debugTitles.first == "Copy Path",
                    palette.debugTitles.joined(separator: " | "))
                // Return on Copy Path, for every item: nothing was selected.
                palette.debugRunSelected()
                let paths = NSPasteboard.general.string(forType: .string) ?? ""
                check(
                    "Return runs it and closes the palette",
                    !shelf.debugItemList.isShowingActions && paths.split(separator: "\n").count == shelf.items.count,
                    "\(paths.split(separator: "\n").count) path(s)")
            }

            func checkClipboard(_ shelf: ShelfController, textName: String) async {
                await run(.copyPath, on: ["a.txt"], of: shelf)
                let path = NSPasteboard.general.string(forType: .string)
                check(
                    "Copy Path", path == root.appendingPathComponent("a.txt").path, path == nil ? "nothing" : "a path")
                await run(.copyText, on: ["a.txt", "b.txt", textName, "tool"], of: shelf)
                let text = NSPasteboard.general.string(forType: .string) ?? ""
                check(
                    "Copy Text: text files only, a blank line between", text == "alpha\n\nbeta\n\nHello palette",
                    "\(text.debugDescription)")
            }

            func checkCompress(_ shelf: ShelfController) async {
                await run(.compress, on: ["a.txt", "Docs"], of: shelf)
                let archive = shelf.items.first { $0.url.lastPathComponent == "Archive.zip" }
                let listed = archive.map(unzipped) ?? []
                check(
                    "Compress: an archive on the shelf, Finder's layout",
                    archive?.origin == .materialized && listed == ["Docs", "Docs/inside.txt", "a.txt"],
                    "[\(listed.joined(separator: ", "))]")

                let before = shelf.items.count
                let directoriesBefore = itemDirectories()
                shelf.debugActions.run(.compress, on: targets(shelf, named: ["big.bin"]))
                try? await Task.sleep(for: .seconds(0.5))
                let wasRunning = shelf.debugActions.isRunning
                let firstStop = shelf.debugActions.cancel()
                let secondStop = shelf.debugActions.cancel()
                check(
                    "Esc stops once; a second Esc does what Esc otherwise does", firstStop && !secondStop,
                    "first \(firstStop), second \(secondStop)")
                let ended = await wait(seconds: 5) { !shelf.debugActions.isRunning }
                // Cleanup only removes, so anything new is what the stopped archive left.
                let leftovers = itemDirectories().subtracting(directoriesBefore)
                check(
                    "stopping Compress leaves nothing",
                    wasRunning && ended && shelf.items.count == before && leftovers.isEmpty,
                    "was running \(wasRunning), ended \(ended), items \(before)→\(shelf.items.count), new item folders \(leftovers.count)"
                )
            }

            /// The item directories in Holdall's storage.
            private func itemDirectories() -> Set<String> {
                Set((try? FileManager.default.contentsOfDirectory(atPath: storageRoot.path)) ?? [])
            }

            func checkTransfers(_ shelf: ShelfController, saved: UUID) async {
                await run(.copy(to: .saved(saved)), on: ["a.txt"], of: shelf)
                let copy = try? String(contentsOf: destination.appendingPathComponent("a 2.txt"), encoding: .utf8)
                let kept = try? String(contentsOf: destination.appendingPathComponent("a.txt"), encoding: .utf8)
                check(
                    "Copy to a saved folder: a free name, nothing overwritten", copy == "alpha" && kept == "old",
                    "[\(contents(of: destination).joined(separator: ", "))]")

                await run(.copy(to: .saved(saved)), on: ["tool"], of: shelf)
                check(
                    "Copy skips a tool", !contents(of: destination).contains("tool"),
                    "[\(contents(of: destination).joined(separator: ", "))]")

                await run(.move(to: .saved(saved)), on: ["b.txt"], of: shelf)
                let moved = shelf.items.first { $0.url.lastPathComponent == "b.txt" }
                check(
                    "Move: the item follows its file",
                    moved?.url.deletingLastPathComponent().standardizedFileURL.path
                        == destination.standardizedFileURL.path
                        && !FileManager.default.fileExists(atPath: root.appendingPathComponent("b.txt").path),
                    moved.map { "now in \($0.url.deletingLastPathComponent().lastPathComponent)" }
                        ?? "gone from the shelf")

                await run(.moveToTrash, on: ["Docs"], of: shelf)
                check(
                    "Move to Trash: gone from the shelf, in the Trash",
                    !shelf.items.contains { $0.url.lastPathComponent == "Docs" } && contents(of: bin) == ["Docs"],
                    "bin [\(contents(of: bin).joined(separator: ", "))]")
            }

            func checkImageAndPDFActions() async {
                guard let ocrImage = makeTextPNG(text: "HOLDALL 2026", named: "ocr.png", withExif: true),
                    let secondImage = makeTextPNG(text: "SECOND PAGE", named: "second.png", withExif: false)
                else {
                    check("image fixtures", false, "could not write PNGs")
                    return
                }
                let shelf = coordinator.openShelf(holding: .files([ocrImage, secondImage]), at: nil)
                defer { shelf.close() }

                let pngChoices = shelf.debugActions.choices(for: targets(shelf, named: ["ocr.png"])).map(\.action)
                check(
                    "PNG choices hide redundant Convert to PNG",
                    pngChoices.contains(.stripMetadata) && pngChoices.contains(.extractText)
                        && pngChoices.contains(.convertImage(.jpeg)) && !pngChoices.contains(.convertImage(.png)),
                    "\(pngChoices.count) choice(s)")

                // Strip Metadata
                await run(.stripMetadata, on: ["ocr.png"], of: shelf)
                let stripped = shelf.items.first {
                    $0.origin == .materialized && $0.url.pathExtension.lowercased() == "png"
                }
                let strippedComment: String? = stripped.flatMap { item in
                    guard let source = CGImageSourceCreateWithURL(item.url as CFURL, nil),
                        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
                    else { return nil }
                    return exif[kCGImagePropertyExifUserComment] as? String
                }
                check(
                    "Strip Metadata produces clean PNG",
                    stripped != nil && strippedComment == nil,
                    "produced=\(stripped != nil), exifCommentNil=\(strippedComment == nil)")

                // Convert Image -> JPEG
                await run(.convertImage(.jpeg), on: ["ocr.png"], of: shelf)
                let jpeg = shelf.items.first {
                    $0.origin == .materialized && $0.url.pathExtension.lowercased() == "jpg"
                }
                check("Convert to JPEG", jpeg != nil, "produced=\(jpeg != nil)")

                // Extract Text (OCR)
                NSPasteboard.general.clearContents()
                await run(.extractText, on: ["ocr.png"], of: shelf)
                let recognized = (NSPasteboard.general.string(forType: .string) ?? "").uppercased()
                check("Extract Text (OCR)", recognized.contains("HOLDALL"), "chars=\(recognized.count)")

                // Images to PDF (2 pages) + second 1-page PDF -> Merge PDFs (3 pages)
                await run(.imagesToPDF, on: ["ocr.png", "second.png"], of: shelf)
                let firstPDF = shelf.items.first {
                    $0.origin == .materialized && $0.url.pathExtension.lowercased() == "pdf"
                }
                let firstPages = firstPDF.flatMap { PDFDocument(url: $0.url)?.pageCount } ?? 0
                check("Images to PDF", firstPages == 2, "pages=\(firstPages)")

                await run(.imagesToPDF, on: ["second.png"], of: shelf)
                let pdfs = shelf.items.filter {
                    $0.origin == .materialized && $0.url.pathExtension.lowercased() == "pdf"
                }
                if pdfs.count >= 2 {
                    let pdfTargets = pdfs.prefix(2).map { ActionRunner.Target(url: $0.url, item: $0) }
                    shelf.debugActions.run(.mergePDFs, on: pdfTargets)
                    _ = await wait(seconds: 30) { !shelf.debugActions.isRunning }
                    let merged = shelf.items.last {
                        $0.origin == .materialized && $0.url.pathExtension.lowercased() == "pdf"
                            && !pdfs.contains($0)
                    }
                    let mergedPages = merged.flatMap { PDFDocument(url: $0.url)?.pageCount } ?? 0
                    check("Merge PDFs", mergedPages == 3, "pages=\(mergedPages)")

                    // Password-Protect PDF and Batch Rename offered for materialized items.
                    let pdfChoices = shelf.debugActions.choices(for: pdfTargets)
                    let offersProtect = pdfChoices.contains { $0.action == .protectPDF && $0.isEnabled }
                    let offersBatchRename = pdfChoices.contains { $0.action == .batchRename && $0.isEnabled }
                    check(
                        "Protect PDF and Batch Rename offered", offersProtect && offersBatchRename,
                        "protect=\(offersProtect) batchRename=\(offersBatchRename)")
                } else {
                    check("Merge PDFs", false, "only \(pdfs.count) PDF(s)")
                }

                // Resize Image (50%) and Shrink Image (JPEG).
                let beforeResize = Set(shelf.items.map(\.id))
                await run(.resizeImage(.half), on: ["second.png"], of: shelf)
                let resized = shelf.items.first { !beforeResize.contains($0.id) }
                let resizedWidth = resized.flatMap { url -> Int? in
                    guard let src = CGImageSourceCreateWithURL(url.url as CFURL, nil),
                        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
                    else { return nil }
                    return props[kCGImagePropertyPixelWidth] as? Int
                }
                check("Resize Image (50%)", resizedWidth == 240, "width=\(resizedWidth ?? -1)")

                let beforeShrink = Set(shelf.items.map(\.id))
                await run(.compressImage, on: ["second.png"], of: shelf)
                let shrunk = shelf.items.first { !beforeShrink.contains($0.id) }
                check(
                    "Shrink Image (JPEG)", shrunk?.url.pathExtension.lowercased() == "jpg",
                    "ext=\(shrunk?.url.pathExtension ?? "none")")
            }

            private func makeTextPNG(text: String, named name: String, withExif: Bool) -> URL? {
                // The resize check measures pixels. lockFocus() would double the fixture on Retina.
                guard
                    let bitmap = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 140, bitsPerSample: 8, samplesPerPixel: 4,
                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                    let context = NSGraphicsContext(bitmapImageRep: bitmap)
                else { return nil }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                NSColor.white.setFill()
                NSRect(origin: .zero, size: bitmap.size).fill()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.boldSystemFont(ofSize: 44),
                    .foregroundColor: NSColor.black,
                ]
                NSAttributedString(string: text, attributes: attrs).draw(at: NSPoint(x: 32, y: 42))
                NSGraphicsContext.restoreGraphicsState()
                guard let cgImage = bitmap.cgImage else { return nil }
                let url = root.appendingPathComponent(name)
                guard
                    let dest = CGImageDestinationCreateWithURL(
                        url as CFURL, UTType.png.identifier as CFString, 1, nil)
                else { return nil }
                let props: CFDictionary? =
                    withExif
                    ? [kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret-note"]] as CFDictionary
                    : nil
                CGImageDestinationAddImage(dest, cgImage, props)
                return CGImageDestinationFinalize(dest) ? url : nil
            }

            private var storageRoot: URL {
                (try? ItemStorage.applicationDefault().rootDirectory) ?? FileManager.default.temporaryDirectory
            }

            /// What an archive holds, unpacked with `ditto` into the check's folder.
            private func unzipped(_ item: ShelfItem) -> [String] {
                let out = root.appendingPathComponent("Unzipped-\(UUID().uuidString)")
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                process.arguments = ["-x", "-k", item.url.path, out.path]
                guard (try? process.run()) != nil else { return [] }
                process.waitUntilExit()
                return ((FileManager.default.enumerator(atPath: out.path)?.allObjects as? [String]) ?? [])
                    .filter { !$0.hasPrefix("__MACOSX") }.sorted()
            }
        }
    }

    /// The clipboard as it was, to put back after a check.
    @MainActor
    struct DebugClipboard {
        private let items: [[NSPasteboard.PasteboardType: Data]]

        static func save() -> DebugClipboard {
            DebugClipboard(
                items: (NSPasteboard.general.pasteboardItems ?? []).map { item in
                    Dictionary(
                        uniqueKeysWithValues: item.types.compactMap { type in
                            item.data(forType: type).map { (type, $0) }
                        })
                })
        }

        func restore() {
            NSPasteboard.general.clearContents()
            let restored = items.map { saved in
                let item = NSPasteboardItem()
                for (type, data) in saved { item.setData(data, forType: type) }
                return item
            }
            NSPasteboard.general.writeObjects(restored)
        }
    }
#endif
