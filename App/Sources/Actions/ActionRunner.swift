import AppKit
import ShelfCore
import os

/// Runs actions on one shelf's items (ADR 0021): one at a time, with file work off the main thread, and the result
/// applied to the shelf. Quick Look, Rename and Remove from Shelf belong to the item list and are run there.
@MainActor
final class ActionRunner {
    /// An item an action is for: a shelf item, or a file inside a folder opened from one.
    struct Target {
        let url: URL
        let item: ShelfItem?
    }

    /// An action as the palette and menus show it.
    struct Choice {
        let action: ShelfAction
        let title: String
        let availability: ActionAvailability

        var isEnabled: Bool { availability.isAvailable }
        /// Why it's dimmed.
        var refusal: String? {
            if case .refused(let reason) = availability { reason } else { nil }
        }
    }

    /// What running actions does to the shelf, set by its controller.
    var addItems: ([ShelfItem]) -> Void = { _ in }
    var removeItems: (Set<UUID>) -> Void = { _ in }
    /// Points moved items at where they are now, all at once.
    var replaceItems: ([(id: UUID, url: URL, origin: ShelfItem.Origin)]) -> Void = { _ in }
    /// A message while an action runs (`nil` once it ended), and the line it leaves when done.
    var onActivity: (String?) -> Void = { _ in }
    var onReport: (_ message: String, _ isError: Bool) -> Void = { _, _ in }
    /// Whether the shelf is still open (checked after modal prompts before starting file work).
    var isShelfOpen: () -> Bool = { true }

    private let storage: ItemStorage
    private let savedFolders: SavedFolders?
    private var running: Task<Void, Never>?
    /// True while a modal action prompt is on screen, so the shelf treats the action as in flight.
    private var isPrompting = false
    /// Tells file work in progress to stop after the item it's on: waiting for it isn't abandoned, so the shelf
    /// learns what was done.
    private var stopFlag: OSAllocatedUnfairLock<Bool>?
    /// Whether stopping cancels the running task: only for work that cleans up after itself when cancelled
    /// (compressing). Copies, moves and the Trash are waited for, so their results reach the shelf.
    private var cancelsTask = false
    /// Whether the action running was asked to stop.
    private var stopRequested = false

    /// Actions run lately, most recent first, across shelves and launches: the palette ranks them first among equal
    /// matches. Unreadable data from a newer version is left alone rather than overwritten.
    private static let recentKey = "recentActions"
    private static var recentStorage: (store: RecentActions, writable: Bool) = {
        guard let raw = UserDefaults.standard.object(forKey: recentKey) else {
            return (RecentActions(), true)
        }
        guard let data = raw as? Data else {
            Log.actions.error("Saved recent actions unreadable: unexpected type")
            return (RecentActions(), false)
        }
        do {
            return (try RecentActions(data: data), true)
        } catch {
            Log.actions.error("Saved recent actions unreadable: \(error.logCode, privacy: .public)")
            return (RecentActions(), false)
        }
    }()

    static var recent: [ShelfAction] { recentStorage.store.actions }

    private static func recordRecent(_ action: ShelfAction) {
        recentStorage.store.record(action)
        guard recentStorage.writable, let data = try? recentStorage.store.encoded() else { return }
        UserDefaults.standard.set(data, forKey: recentKey)
    }

    init(storage: ItemStorage, savedFolders: SavedFolders?) {
        self.storage = storage
        self.savedFolders = savedFolders
    }

    var isRunning: Bool { running != nil || isPrompting }

    /// Quit must wait for the outcome before it knows which files are on the shelf.
    private(set) var isChangingFiles = false

    /// The actions offered for `targets`, in catalog order, hidden ones left out.
    func choices(for targets: [Target]) -> [Choice] {
        let subjects = targets.map {
            ActionSubject(url: $0.url, isOwned: $0.item?.origin == .materialized, isOnShelf: $0.item != nil)
        }
        return ShelfAction.catalog(savedFolders: savedFolders?.ids ?? []).compactMap { action in
            let availability = ActionAvailability.of(action, for: subjects)
            guard availability != .hidden else { return nil }
            return Choice(action: action, title: title(of: action), availability: availability)
        }
    }

    func title(of action: ShelfAction) -> String {
        action.title { [savedFolders] in savedFolders?.name(of: $0) }
    }

    /// Runs `action` on `targets`. Refused while another action runs on this shelf.
    func run(_ action: ShelfAction, on targets: [Target]) {
        guard !isRunning else {
            NSSound.beep()
            onReport("Another action is still running. Press Esc to stop it.", true)
            return
        }
        let subjects = targets.map {
            ActionSubject(url: $0.url, isOwned: $0.item?.origin == .materialized, isOnShelf: $0.item != nil)
        }
        guard case .available(let eligible, let skipped) = ActionAvailability.of(action, for: subjects) else {
            NSSound.beep()
            return
        }
        let chosen = eligible.map { targets[$0] }
        let skippedOutcomes = skipped.map { FileTransfer.Outcome.skipped($0.reason) }
        func beginAction() {
            Self.recordRecent(action)
            Log.actions.notice(
                "Running \(action.logName, privacy: .public) on \(chosen.count, privacy: .public) item(s)")
        }
        switch action {
        case .open:
            beginAction()
            chosen.forEach { NSWorkspace.shared.open($0.url) }
        case .showInFinder:
            beginAction()
            NSWorkspace.shared.activateFileViewerSelecting(chosen.map(\.url))
        case .copyPath:
            beginAction()
            copyToClipboard(ActionText.paths(of: chosen.map(\.url)))
            onReport(chosen.count == 1 ? "Copied the path" : "Copied \(chosen.count) paths", false)
        case .copyText:
            beginAction()
            start("Copying text…", cancelsTask: true) { [weak self] in await self?.copyText(of: chosen.map(\.url)) }
        case .extractText:
            beginAction()
            start("Extracting text…", cancelsTask: true) { [weak self] in
                await self?.extractText(from: chosen.map(\.url))
            }
        case .stripMetadata:
            beginAction()
            start("Stripping metadata from \(Self.count(chosen.count))…", cancelsTask: true) { [weak self] in
                await self?.transformFiles(chosen.map(\.url), verb: "Stripped metadata from", noun: ("image", "images"))
                { url, dir in
                    try ImageActions.stripMetadata(from: url, into: dir)
                }
            }
        case .resizeImage(let preset):
            beginAction()
            start("Resizing \(Self.count(chosen.count))…", cancelsTask: true) { [weak self] in
                await self?.transformFiles(chosen.map(\.url), verb: "Resized", noun: ("image", "images")) { url, dir in
                    try ImageActions.resize(url, preset: preset, into: dir)
                }
            }
        case .compressImage:
            beginAction()
            start("Compressing \(Self.count(chosen.count))…", cancelsTask: true) { [weak self] in
                await self?.transformFiles(chosen.map(\.url), verb: "Compressed", noun: ("image", "images")) {
                    url, dir in
                    try ImageActions.compress(url, into: dir)
                }
            }
        case .convertImage(let format):
            beginAction()
            start("Converting \(Self.count(chosen.count)) to \(format.title)…", cancelsTask: true) { [weak self] in
                await self?.transformFiles(chosen.map(\.url), verb: "Converted", noun: ("image", "images")) {
                    url, dir in
                    try ImageActions.convert(url, to: format, into: dir)
                }
            }
        case .imagesToPDF:
            beginAction()
            start("Creating PDF from \(Self.count(chosen.count))…", cancelsTask: true) { [weak self] in
                await self?.imagesToPDF(chosen.map(\.url))
            }
        case .mergePDFs:
            beginAction()
            start("Merging \(chosen.count) PDFs…", cancelsTask: true) { [weak self] in
                await self?.mergePDFs(chosen.map(\.url))
            }
        case .protectPDF:
            isPrompting = true
            let password = promptForPDFPassword(count: chosen.count)
            isPrompting = false
            onActivity(nil)
            guard let password, isShelfOpen() else { return }
            beginAction()
            start("Password-protecting \(Self.count(chosen.count))…", cancelsTask: true) { [weak self] in
                await self?.transformFiles(
                    chosen.map(\.url), verb: "Password-protected", noun: ("PDF", "PDFs"),
                    failureVerb: "protected"
                ) { url, dir in
                    try PDFActions.protect(url, password: password, into: dir)
                }
            }
        case .batchRename:
            let inputs: [BatchRename.Input] = chosen.compactMap { target in
                guard let item = target.item else { return nil }
                let fileName = target.url.lastPathComponent
                let displayName =
                    ShelfItem.isLinkFile(target.url)
                    ? target.url.deletingPathExtension().lastPathComponent
                    : fileName
                let folder = target.url.deletingLastPathComponent().path
                return BatchRename.Input(
                    id: item.id, fileName: fileName, displayName: displayName, directoryPath: folder)
            }
            isPrompting = true
            let plan = BatchRenameDialog.prompt(for: inputs, skippedCount: skippedOutcomes.count)
            isPrompting = false
            onActivity(nil)
            guard let plan, isShelfOpen() else { return }
            beginAction()
            start("Renaming \(Self.count(plan.changedCount))…", changesFiles: true) { [weak self] in
                await self?.batchRename(chosen, plan: plan, skipped: skippedOutcomes)
            }
        case .compress:
            beginAction()
            start("Compressing \(Self.count(chosen.count))…", cancelsTask: true) { [weak self] in
                await self?.compress(chosen.map(\.url))
            }
        case .moveToTrash:
            beginAction()
            start("Moving \(Self.count(chosen.count)) to the Trash…", changesFiles: true) { [weak self] in
                await self?.trash(chosen, skipped: skippedOutcomes)
            }
        case .copy(let destination), .move(let destination):
            beginAction()
            let mode: FileTransfer.Mode = if case .copy = action { .copy } else { .move }
            start(nil, changesFiles: mode == .move) { [weak self] in
                await self?.transfer(chosen, skipped: skippedOutcomes, to: destination, mode: mode)
            }
        case .quickLook, .rename, .moveToNewShelf, .removeFromShelf:
            // The item list's own.
            break
        }
    }

    /// Stops the action running, if any: compressing at once, copies and moves after the item they're on.
    /// Returns whether this asked it to stop: `false` when nothing runs or it was asked already, so a second Esc
    /// does what Esc otherwise does.
    @discardableResult
    func cancel() -> Bool {
        guard let running, !stopRequested else { return false }
        stopRequested = true
        stopFlag?.withLock { $0 = true }
        if cancelsTask { running.cancel() }
        // Copies, moves and the Trash end after the item they're on, which can take a while; cleaning up after a
        // stopped Compress can too. Until the action ends, `show` keeps this.
        onActivity(cancelsTask ? "Stopping…" : "Stopping after this item…")
        return true
    }

    /// Shows what the running action is doing, unless it was asked to stop: then the shelf keeps saying so, and never
    /// again "Esc stops", which a second Esc wouldn't.
    private func show(_ activity: String) {
        guard !stopRequested else { return }
        onActivity(activity)
    }

    // MARK: Running

    private func start(
        _ activity: String?, cancelsTask: Bool = false, changesFiles: Bool = false,
        _ work: @escaping @MainActor () async -> Void
    ) {
        let flag = OSAllocatedUnfairLock(initialState: false)
        stopFlag = flag
        stopRequested = false
        self.cancelsTask = cancelsTask
        isChangingFiles = changesFiles
        if let activity { onActivity(activity) }
        running = Task { [weak self] in
            await work()
            guard let self else { return }
            running = nil
            isChangingFiles = false
            stopFlag = nil
            onActivity(nil)
        }
    }

    /// For file work that must be waited for to the end: it stops between items when asked (`cancel`).
    private var stopping: Cancellation {
        let flag = stopFlag
        return Cancellation { flag?.withLock { $0 } ?? false }
    }

    private func copyText(of urls: [URL]) async {
        let read: Result<ActionText.Copied, any Error>
        do {
            // Stopped or past its time, the reading stops after the file it's on, giving its turn back.
            read = .success(
                try await BlockingIO.fileSystem.run(until: .now + .seconds(10)) { cancellation in
                    ActionText.text(of: urls, cancellation: cancellation)
                })
        } catch {
            read = .failure(error)
        }
        // Stopped: nothing is copied, and nothing needs saying.
        guard !Task.isCancelled else { return }
        if case .failure(let error) = read, error is BlockingIO.TimedOut {
            NSSound.beep()
            onReport("The text took too long to read.", true)
            return
        }
        guard case .success(let copied) = read, !copied.text.isEmpty else {
            NSSound.beep()
            onReport("There was no text to copy.", true)
            return
        }
        copyToClipboard(copied.text)
        onReport(
            copied.isCut ? "Copied the text, cut at 1 MB a file and 10 MB in all" : "Copied the text", copied.isCut)
    }

    private func extractText(from urls: [URL]) async {
        let extracted: Result<ImageActions.ExtractedText, any Error>
        let deadline: Duration = .seconds(max(60, urls.count * 15))
        do {
            extracted = .success(
                try await BlockingIO.fileSystem.run(until: .now + deadline) { cancellation in
                    ImageActions.extractText(from: urls, cancellation: cancellation)
                })
        } catch {
            extracted = .failure(error)
        }
        guard !Task.isCancelled else { return }
        if case .failure(let error) = extracted, error is BlockingIO.TimedOut {
            NSSound.beep()
            onReport("Text recognition took too long.", true)
            return
        }
        guard case .success(let result) = extracted, !result.text.isEmpty else {
            NSSound.beep()
            onReport("No text found in \(urls.count == 1 ? "that image" : "those images").", true)
            return
        }
        copyToClipboard(result.text)
        Haptics.confirm()
        onReport("Copied text from \(Self.count(result.processed))", result.failed > 0)
    }

    private func transformFiles(
        _ urls: [URL], verb: String, noun: (singular: String, plural: String),
        failureVerb: String = "processed",
        transform: @escaping @Sendable (URL, URL) throws -> URL
    ) async {
        let storage = storage
        let io = BlockingIO.fileSystem
        var produced: [ShelfItem] = []
        var protectedDirectories: [URL] = []
        defer {
            for directory in protectedDirectories { Self.archivesInProgress.remove(directory) }
        }
        var failedCount = 0
        var lockedPDFCount = 0
        for url in urls {
            guard !Task.isCancelled else { break }
            let directory = await Task {
                try? await io.run(until: .now + .seconds(20)) { try storage.makeItemDirectory() }
            }.value
            guard let directory else {
                failedCount += 1
                continue
            }
            Self.archivesInProgress.insert(directory)
            protectedDirectories.append(directory)
            if Task.isCancelled {
                _ = try? await io.runToEnd { _ in try FileManager.default.removeItem(at: directory) }
                Self.archivesInProgress.remove(directory)
                break
            }
            let result: Result<URL, any Error>
            do {
                // Waited to the end of the current write before any cleanup removes `directory`.
                result = .success(try await io.runToEnd { _ in try transform(url, directory) })
            } catch {
                result = .failure(error)
            }
            if case .success(let output) = result, !Task.isCancelled {
                produced.append(ShelfItem(url: output, origin: .materialized))
            } else {
                _ = try? await io.runToEnd { _ in try FileManager.default.removeItem(at: directory) }
                Self.archivesInProgress.remove(directory)
                if !Task.isCancelled {
                    failedCount += 1
                    if case .failure(let error) = result {
                        if let pdfError = error as? PDFActions.Failure, pdfError == .lockedPDF {
                            lockedPDFCount += 1
                        }
                        Log.actions.error("Transform failed: \(error.logCode, privacy: .public)")
                    }
                }
            }
        }
        if !produced.isEmpty {
            addItems(produced)
            Haptics.confirm()
        }
        if Task.isCancelled {
            onReport(produced.isEmpty ? "Stopped" : "\(verb) \(Self.count(produced.count)). Stopped", false)
        } else if failedCount == 0 {
            onReport("\(verb) \(Self.count(produced.count))", false)
        } else if produced.isEmpty {
            NSSound.beep()
            if lockedPDFCount == failedCount {
                onReport(
                    urls.count == 1
                        ? "That PDF is already password-protected."
                        : "Those PDFs are already password-protected.", true)
            } else {
                onReport("The \(urls.count == 1 ? noun.singular : noun.plural) couldn't be \(failureVerb).", true)
            }
        } else {
            NSSound.beep()
            onReport("\(verb) \(produced.count) of \(Self.count(urls.count))", true)
        }
    }

    /// Prompts for a password to encrypt one or more PDFs. Returns `nil` when cancelled; never logs the password.
    private func promptForPDFPassword(count: Int) -> String? {
        var note: String?
        while true {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = count == 1 ? "Password-Protect PDF" : "Password-Protect \(count) PDFs"
            alert.informativeText =
                note
                ?? "Holdall will create a password-protected copy on this shelf. Your original file won't be changed."
            alert.addButton(withTitle: "Protect")
            alert.addButton(withTitle: "Cancel")

            let passwordField = NSSecureTextField(frame: NSRect(x: 0, y: 30, width: 240, height: 24))
            passwordField.placeholderString = "Password"
            let confirmField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
            confirmField.placeholderString = "Confirm Password"
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 56))
            container.addSubview(passwordField)
            container.addSubview(confirmField)
            alert.accessoryView = container
            alert.window.initialFirstResponder = passwordField

            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            let password = passwordField.stringValue
            let confirm = confirmField.stringValue
            if password.isEmpty {
                NSSound.beep()
                note = "Enter a password to protect the PDF."
                continue
            }
            if !PDFActions.isSupportedPassword(password) {
                NSSound.beep()
                note = "Use standard ASCII letters, numbers, and symbols for PDF passwords."
                continue
            }
            if password != confirm {
                NSSound.beep()
                note = "The passwords didn't match. Try again."
                continue
            }
            return password
        }
    }

    private func imagesToPDF(_ urls: [URL]) async {
        let name = ImageActions.pdfName(for: urls)
        await buildSingleOutput(named: name, failureMessage: "The PDF couldn't be made.") { destination, cancellation in
            try ImageActions.makePDF(from: urls, to: destination, cancellation: cancellation)
            return "Made “\(name)”"
        }
    }

    private func mergePDFs(_ urls: [URL]) async {
        let name = "Merged.pdf"
        await buildSingleOutput(named: name, failureMessage: "The PDFs couldn't be merged.") {
            destination, cancellation in
            let pages = try PDFActions.merge(urls, to: destination, cancellation: cancellation)
            return "Merged \(pages) \(pages == 1 ? "page" : "pages") into “\(name)”"
        }
    }

    /// Creates one materialized output file in Holdall storage off the main thread, protecting it from cleanup while
    /// it builds and waiting for the worker to exit before deleting its directory on cancellation or failure.
    private func buildSingleOutput(
        named name: String,
        failureMessage: String,
        work: @escaping @Sendable (URL, Cancellation) throws -> String
    ) async {
        let storage = storage
        let io = BlockingIO.fileSystem
        let made = await Task { try? await io.run(until: .now + .seconds(20)) { try storage.makeItemDirectory() } }
            .value
        guard let directory = made else {
            NSSound.beep()
            onReport(failureMessage, true)
            return
        }
        let output = directory.appendingPathComponent(name)
        Self.archivesInProgress.insert(output)
        defer { Self.archivesInProgress.remove(output) }
        do {
            try Task.checkCancellation()
            let summary = try await io.runToEnd { cancellation in try work(output, cancellation) }
            try Task.checkCancellation()
            addItems([ShelfItem(url: output, origin: .materialized)])
            Haptics.confirm()
            onReport(summary, false)
        } catch {
            _ = try? await io.runToEnd { _ in try FileManager.default.removeItem(at: directory) }
            if error is CancellationError {
                onReport("Stopped", false)
            } else if let pdfError = error as? PDFActions.Failure, pdfError == .lockedPDF {
                NSSound.beep()
                onReport("Password-protected PDFs can't be merged.", true)
            } else {
                failed(failureMessage, error)
            }
        }
    }

    /// Archives being made, kept out of storage cleanup until they're on their shelf: until then nothing refers to
    /// them, and a long one would outlast cleanup's grace period.
    private(set) static var archivesInProgress: Set<URL> = []

    private func compress(_ urls: [URL]) async {
        let storage = storage
        let name = Archiver.archiveName(for: urls)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("Compress-\(UUID().uuidString)")
        let io = BlockingIO.fileSystem
        // Waited for to its end, even if stopped meanwhile, so that the folder is known and can be removed.
        let made = await Task { try? await io.run(until: .now + .seconds(20)) { try storage.makeItemDirectory() } }
            .value
        guard let directory = made else {
            NSSound.beep()
            onReport("The archive couldn't be made.", true)
            Log.actions.error("Compressing: no item directory")
            return
        }
        let archive = directory.appendingPathComponent(name)
        Self.archivesInProgress.insert(archive)
        defer { Self.archivesInProgress.remove(archive) }
        do {
            try Task.checkCancellation()
            try await Archiver.archive(urls, to: archive, staging: staging)
            addItems([ShelfItem(url: archive, origin: .materialized)])
            onReport("Made “\(name)”", false)
            Log.actions.notice("Compressed \(urls.count, privacy: .public) item(s)")
        } catch {
            // To its end even though stopped: cancelled, `run` would stop waiting before removing anything.
            _ = try? await io.runToEnd { _ in try FileManager.default.removeItem(at: directory) }
            if error is CancellationError {
                onReport("Stopped compressing", false)
                Log.actions.notice("Compressing stopped")
            } else {
                failed("The archive couldn't be made.", error)
            }
        }
    }

    private func batchRename(
        _ targets: [Target], plan: BatchRename.Plan, skipped: [FileTransfer.Outcome]
    ) async {
        let targetsByID = Dictionary(
            targets.compactMap { target -> (UUID, Target)? in
                guard let id = target.item?.id else { return nil }
                return (id, target)
            },
            uniquingKeysWith: { first, _ in first })

        var planned: [(id: UUID, url: URL, proposedName: String)] = []
        for entry in plan.entries {
            guard case .rename(let proposedName, _) = entry.status, let target = targetsByID[entry.id] else {
                continue
            }
            planned.append((entry.id, target.url, proposedName))
        }
        guard !planned.isEmpty else { return }

        let pairs = planned.map { ($0.url, $0.proposedName) }
        let storage = storage
        guard
            let results = await Task(operation: {
                try? await BlockingIO.fileSystem.run { storage.batchRename(pairs) }
            }).value
        else { return }

        var renamed: [(id: UUID, url: URL, origin: ShelfItem.Origin)] = []
        var outcomes: [FileTransfer.Outcome] = []
        for (item, result) in zip(planned, results) {
            switch result {
            case .success(let newURL):
                renamed.append((item.id, newURL, .materialized))
                outcomes.append(.done(newURL))
            case .failure(let error):
                let reason =
                    (error as? FileRename.Failure).map(BatchRename.reason(for:)) ?? "Couldn’t be renamed"
                outcomes.append(.failed(reason))
                Log.actions.error("Batch rename failed: \(error.logCode, privacy: .public)")
            }
        }
        if !renamed.isEmpty {
            replaceItems(renamed)
            Haptics.confirm()
        }
        report(ActionReport(verb: "Renamed", outcomes: outcomes + skipped))
    }

    private func trash(_ targets: [Target], skipped: [FileTransfer.Outcome]) async {
        let urls = targets.map(\.url)
        let stopping = stopping
        let trash = Self.trash
        // Waited for to the end, even if this task were cancelled (an unstructured task isn't): the shelf must learn
        // what went. Stopping goes through `stopping`, between items.
        guard
            let outcomes = await Task(operation: {
                try? await BlockingIO.fileSystem.run { FileTransfer.trash(urls, cancellation: stopping, with: trash) }
            }).value
        else { return }
        var gone: Set<UUID> = []
        for (target, outcome) in zip(targets, outcomes) {
            if case .done = outcome, let id = target.item?.id { gone.insert(id) }
        }
        removeItems(gone)
        report(ActionReport(verb: "Moved", place: "to the Trash", outcomes: outcomes + skipped))
    }

    private func transfer(
        _ targets: [Target], skipped: [FileTransfer.Outcome], to destination: ShelfAction.Destination,
        mode: FileTransfer.Mode
    ) async {
        guard let savedFolders else { return }
        let folder: URL
        let place: String
        switch destination {
        case .choose:
            guard let chosen = await savedFolders.choose(prompt: mode == .copy ? "Copy Here" : "Move Here") else {
                return
            }
            folder = chosen.url
            place = "to “\(chosen.name)”"
        case .saved(let id):
            let name = savedFolders.name(of: id) ?? "Folder"
            // A network volume that doesn't answer can take a while to say so.
            show("Opening “\(name)”…")
            guard let opened = await savedFolders.open(id) else {
                NSSound.beep()
                onReport(
                    "“\(name)” can't be found. Choose it again with \(mode == .copy ? "Copy" : "Move") to Folder…", true
                )
                return
            }
            folder = opened
            place = "to “\(name)”"
        }
        show("\(mode == .copy ? "Copying" : "Moving") \(Self.count(targets.count))…")
        let urls = targets.map(\.url)
        let stopping = stopping
        // Waited for to the end, even if this task were cancelled (an unstructured task isn't): the shelf must learn
        // what moved. Stopping goes through `stopping`, between items.
        guard
            let outcomes = await Task(operation: {
                try? await BlockingIO.fileSystem.run {
                    FileTransfer.transfer(urls, to: folder, mode: mode, cancellation: stopping)
                }
            }).value
        else { return }
        if mode == .move {
            // Out of Holdall's storage, it's the user's file from now on. A folder chosen for it is the user's, never
            // inside Holdall's container, so no path needs comparing.
            let moved = zip(targets, outcomes).compactMap { target, outcome -> (UUID, URL, ShelfItem.Origin)? in
                guard case .done(let url?) = outcome, let item = target.item, url != target.url else { return nil }
                return (item.id, url, .userFile)
            }
            if !moved.isEmpty { replaceItems(moved) }
        }
        report(ActionReport(verb: mode == .copy ? "Copied" : "Moved", place: place, outcomes: outcomes + skipped))
    }

    // MARK: Helpers

    private func report(_ report: ActionReport) {
        if report.isPartial { NSSound.beep() }
        onReport(report.message, report.isPartial)
        Log.actions.notice("Action ended: partial=\(report.isPartial, privacy: .public)")
    }

    private func failed(_ message: String, _ error: Error) {
        NSSound.beep()
        onReport(message, true)
        // The domain and code only: a description names the file.
        let code = (error as NSError).code
        Log.actions.error("Action failed: \((error as NSError).domain, privacy: .public) \(code, privacy: .public)")
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func count(_ number: Int) -> String {
        number == 1 ? "1 item" : "\(number) items"
    }

    /// How items go to the Trash. The QA hook swaps it for a folder of its own, so checks don't fill the user's Trash.
    static var trash: @Sendable (URL) throws -> URL? = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}

extension ShelfAction {
    /// For logs: no folder names.
    var logName: String {
        switch self {
        case .copy(to: .choose): "copy to chosen folder"
        case .copy(to: .saved): "copy to saved folder"
        case .move(to: .choose): "move to chosen folder"
        case .move(to: .saved): "move to saved folder"
        default: title { _ in nil }
        }
    }
}
