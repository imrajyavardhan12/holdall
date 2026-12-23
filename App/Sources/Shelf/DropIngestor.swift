import AppKit
import ShelfCore

/// Converts dropped content into shelf items.
///
/// Most content becomes items immediately. File promises (Photos, Mail) and links with previews
/// complete asynchronously. Each pending unit settles exactly once through `deliver` (`settles` true), with its
/// item(s) or nothing, so callers can track how many are still pending. A promise holding several files delivers the
/// others as they come (`settles` false).
@MainActor
final class DropIngestor {
    struct Ingestion {
        /// Items available right away.
        let immediate: [ShelfItem]
        /// Units still in flight; each settles once through `deliver`.
        let pendingCount: Int
    }

    /// Hands over items as they arrive. `settles`: this is the unit's first answer, which ends its wait.
    typealias Deliver = @MainActor (_ items: [ShelfItem], _ settles: Bool) -> Void

    /// How long to wait for a promise before switching to its inline fallback image.
    static let fallbackTimeout: Duration = .seconds(8)
    /// How long to wait for a promise that has no fallback before giving up.
    static let hardTimeout: Duration = .seconds(120)

    private let storage: ItemStorage

    /// Fetch page titles and preview images for dropped links (needs network access).
    var fetchesLinkPreviews = true
    let previews = PendingLinkPreviews()

    /// Promise files are written on a background queue, never the main thread.
    private let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Holdall.FilePromises"
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(storage: ItemStorage) {
        self.storage = storage
    }

    func ingest(_ content: DroppedContent, deliver: @escaping Deliver) -> Ingestion {
        do {
            switch content {
            case .files(let urls):
                let byPath = { urls.map { ShelfItem(url: $0, origin: .userFile) } }
                guard urls.contains(where: ShelfItem.isLinkFile) else {
                    return Ingestion(immediate: byPath(), pendingCount: 0)
                }
                // Deliver a mixed drop in order. If a volume stops answering, keep the files by path.
                Task {
                    let identified = try? await BlockingIO.fileSystem.run(until: .now + .seconds(3)) {
                        #if DEBUG
                            urls.forEach(DebugHangingVolume.pause(reading:))
                        #endif
                        return urls.map { ShelfItem(reading: $0, origin: .userFile) }
                    }
                    deliver(identified ?? byPath(), true)
                }
                return Ingestion(immediate: [], pendingCount: 1)
            case .copies(let files):
                let storage = storage
                Task {
                    var stored: [ShelfItem] = []
                    for file in files {
                        do {
                            let item = try await BlockingIO.sharedCopies.runToEnd { _ in
                                ShelfItem(reading: try storage.store(file), origin: .materialized)
                            }
                            stored.append(item)
                        } catch {
                            Log.shelf.error("Could not store a shared file: \(error.logCode, privacy: .public)")
                        }
                    }
                    // The shelf says how many are missing (`ShelfController.ingest`).
                    deliver(stored, true)
                }
                return Ingestion(immediate: [], pendingCount: 1)
            case .promises(let receivers, let fallback):
                // One folder for the whole drop: AppKit requires every receiver of a drag to write to the same place.
                let destination = Result { try storage.makeItemDirectory() }
                for receiver in receivers {
                    receive(
                        receiver, into: destination, fallback: receivers.count == 1 ? fallback : nil, deliver: deliver)
                }
                return Ingestion(immediate: [], pendingCount: receivers.count)
            case .image(let image):
                return Ingestion(immediate: [try materialize(image)], pendingCount: 0)
            case .webLinks(let urls):
                guard fetchesLinkPreviews else {
                    let items = try urls.map {
                        ShelfItem(
                            url: try storage.writeWebLink($0), origin: .materialized, linkKey: LinkIdentity.key(for: $0)
                        )
                    }
                    return Ingestion(immediate: items, pendingCount: 0)
                }
                for url in urls {
                    materializeLinkWithPreview(url, deliver: deliver)
                }
                return Ingestion(immediate: [], pendingCount: urls.count)
            case .text(let text):
                return Ingestion(
                    immediate: [ShelfItem(url: try storage.writeText(text), origin: .materialized)], pendingCount: 0)
            }
        } catch {
            Log.shelf.error("Could not store dropped content: \(error.logCode, privacy: .public)")
            return Ingestion(immediate: [], pendingCount: 0)
        }
    }

    private func materialize(_ image: InlineImage) throws -> ShelfItem {
        let url = try storage.writeImage(image.data, type: image.type, suggestedName: image.suggestedName)
        return ShelfItem(url: url, origin: .materialized)
    }

    /// Writes a `.webloc` named after the page title, with the page's preview image (or the site badge)
    /// as its file icon, so it also shows in Finder after the link is dragged out. Falls back to a plain
    /// link file when the page can't be reached.
    private func materializeLinkWithPreview(_ url: URL, deliver: @escaping Deliver) {
        previews.start {
            await LinkPreviewFetcher.fetch(url)
        } deliver: { [self] preview in
            do {
                let file = try storage.writeWebLink(url, title: preview?.title)
                let artwork = preview?.artwork
                switch artwork {
                case .preview(let image): setIcon(LinkIcon.fitted(preview: image), kind: .preview, on: file)
                case .siteIcon(let icon): setIcon(LinkIcon.badged(with: icon), kind: .icon, on: file)
                case nil: break
                }
                Log.shelf.notice(
                    "Link stored (title: \(preview?.title != nil, privacy: .public), artwork: \(artwork.logDescription, privacy: .public))"
                )
                deliver([ShelfItem(url: file, origin: .materialized, linkKey: LinkIdentity.key(for: url))], true)
            } catch {
                Log.shelf.error("Could not store link: \(error.logCode, privacy: .public)")
                deliver([], true)
            }
        }
    }

    private func setIcon(_ image: NSImage, kind: CustomIconKind, on file: URL) {
        guard NSWorkspace.shared.setIcon(image, forFile: file.path, options: []) else { return }
        do {
            try kind.record(on: file)
        } catch {
            Log.shelf.error("Could not record icon kind: \(error.logCode, privacy: .public)")
        }
    }

    /// Receives one promise's files. What each answer means (a file, a failure, the deadline) is decided by
    /// `PromiseDelivery`: every file of the promise is kept, the wait settles once, and a file that comes after the
    /// fallback stood in for it is deleted alone, never its folder.
    private func receive(
        _ receiver: NSFilePromiseReceiver, into folder: Result<URL, any Error>, fallback: InlineImage?,
        deliver: @escaping Deliver
    ) {
        let started = ContinuousClock.now
        let promise = PromiseState(deliver: deliver, hasFallback: fallback != nil)

        let handle: @MainActor (PromiseDelivery.Action, String, String?) -> Void = { [weak self] action, outcome, key in
            let elapsed = (ContinuousClock.now - started).description
            switch action {
            case .deliver(let url, let settles):
                Log.shelf.notice(
                    "Promise delivered \(settles ? "" : "another file ", privacy: .public)in \(elapsed, privacy: .public)"
                )
                promise.deliver([ShelfItem(url: url, origin: .materialized, linkKey: key)], settles)
            case .useFallback:
                Log.shelf.error(
                    "Promise not delivered after \(elapsed, privacy: .public): \(outcome, privacy: .public)")
                if let fallback, let self, let item = try? self.materialize(fallback) {
                    Log.shelf.notice("Used inline \(fallback.type.identifier, privacy: .public) fallback")
                    promise.deliver([item], true)
                } else {
                    promise.deliver([], true)
                }
            case .settleEmpty:
                Log.shelf.error(
                    "Promise not delivered after \(elapsed, privacy: .public): \(outcome, privacy: .public)")
                promise.deliver([], true)
            case .discard(let url):
                Log.shelf.notice("Discarding a promise file the fallback stood in for (\(outcome, privacy: .public))")
                try? FileManager.default.removeItem(at: url)
            case .none:
                break
            }
            promise.didHandle(action)
        }

        let destination: URL
        switch folder {
        case .success(let url):
            destination = url
        case .failure(let error):
            handle(promise.delivery.fileFailed(), "no destination: \(error.logCode)", nil)
            return
        }

        // AppKit calls this on `promiseQueue`, not the main thread. Written in this main-actor method, it would be
        // main-actor isolated, and Swift 6 traps when it runs elsewhere: so it is `@Sendable`, and only hops back.
        receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: promiseQueue) {
            @Sendable url, error in
            let outcome = error.map { "error: \($0.logCode)" } ?? "ok"
            let key = error == nil ? ShelfItem.readLinkKey(at: url) : nil
            Task { @MainActor in
                handle(error == nil ? promise.delivery.fileArrived(url) : promise.delivery.fileFailed(), outcome, key)
            }
        }
        // Named once receiving has begun; the files' answers come later, on the main actor.
        promise.delivery = PromiseDelivery(expectedFiles: receiver.fileNames.count, hasFallback: fallback != nil)

        let timeout = fallback == nil ? Self.hardTimeout : Self.fallbackTimeout
        promise.timeout = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            handle(promise.delivery.timedOut(), "timed out after \(timeout)", nil)
        }
    }
}

/// One promise's state, shared by its file callbacks and its timeout.
@MainActor
private final class PromiseState {
    var delivery: PromiseDelivery
    /// Kept while the promise can still answer: the named count isn't reliable for legacy promises, so a file can
    /// come after every named one has. AppKit lets go of the reader, and with it this, once the promise is done.
    let deliver: DropIngestor.Deliver
    var timeout: Task<Void, Never>?

    init(deliver: @escaping DropIngestor.Deliver, hasFallback: Bool) {
        self.deliver = deliver
        delivery = PromiseDelivery(expectedFiles: nil, hasFallback: hasFallback)
    }

    func didHandle(_ action: PromiseDelivery.Action) {
        switch action {
        case .deliver(_, settles: true), .useFallback, .settleEmpty:
            // Settled: the deadline no longer matters.
            timeout?.cancel()
            timeout = nil
        case .deliver, .discard, .none:
            break
        }
    }
}

extension LinkPreview.Artwork? {
    fileprivate var logDescription: String {
        switch self {
        case .preview: "preview image"
        case .siteIcon: "site badge"
        case nil: "none"
        }
    }
}
