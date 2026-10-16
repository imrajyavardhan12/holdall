import AppKit
import ShelfCore

/// Converts dropped content into shelf items.
///
/// Most content becomes items immediately. File promises (Photos, Mail) and links with previews
/// complete asynchronously. Each pending unit reports back exactly once through `deliver`, with its
/// item(s) or nothing, so callers can track how many are still pending.
@MainActor
final class DropIngestor {
    struct Ingestion {
        /// Items available right away.
        let immediate: [ShelfItem]
        /// Units still in flight; `deliver` will be called once for each.
        let pendingCount: Int
    }

    /// How long to wait for a promise before switching to its inline fallback image.
    static let fallbackTimeout: Duration = .seconds(8)
    /// How long to wait for a promise that has no fallback before giving up.
    static let hardTimeout: Duration = .seconds(120)

    private let storage: ItemStorage

    /// Fetch page titles and preview images for dropped links (needs network access).
    var fetchesLinkPreviews = true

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

    func ingest(_ content: DroppedContent, deliver: @escaping @MainActor ([ShelfItem]) -> Void) -> Ingestion {
        do {
            switch content {
            case .files(let urls):
                return Ingestion(immediate: urls.map { ShelfItem(url: $0, origin: .userFile) }, pendingCount: 0)
            case .promises(let receivers, let fallback):
                for receiver in receivers {
                    receive(receiver, fallback: receivers.count == 1 ? fallback : nil, deliver: deliver)
                }
                return Ingestion(immediate: [], pendingCount: receivers.count)
            case .image(let image):
                return Ingestion(immediate: [try materialize(image)], pendingCount: 0)
            case .webLinks(let urls):
                guard fetchesLinkPreviews else {
                    let items = try urls.map { ShelfItem(url: try storage.writeWebLink($0), origin: .materialized) }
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
            Log.shelf.error("Could not store dropped content: \(error.localizedDescription, privacy: .public)")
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
    private func materializeLinkWithPreview(_ url: URL, deliver: @escaping @MainActor ([ShelfItem]) -> Void) {
        Task { @MainActor in
            let preview = await LinkPreviewFetcher.fetch(url)
            do {
                let file = try storage.writeWebLink(url, title: preview?.title)
                let artwork = preview?.artwork
                switch artwork {
                case .preview(let image): setIcon(LinkIcon.fitted(preview: image), kind: .preview, on: file)
                case .siteIcon(let icon): setIcon(LinkIcon.badged(with: icon), kind: .icon, on: file)
                case nil: break
                }
                if let destination = preview?.destination, LinkDestination.isWorthRecording(destination, for: url) {
                    do {
                        try LinkDestination.record(destination, on: file)
                    } catch {
                        Log.shelf.error(
                            "Could not record link destination: \(error.localizedDescription, privacy: .public)")
                    }
                }
                Log.shelf.notice(
                    "Link stored (title: \(preview?.title != nil, privacy: .public), artwork: \(artwork.logDescription, privacy: .public))"
                )
                deliver([ShelfItem(url: file, origin: .materialized)])
            } catch {
                Log.shelf.error("Could not store link: \(error.localizedDescription, privacy: .public)")
                deliver([])
            }
        }
    }

    private func setIcon(_ image: NSImage, kind: CustomIconKind, on file: URL) {
        guard NSWorkspace.shared.setIcon(image, forFile: file.path, options: []) else { return }
        do {
            try kind.record(on: file)
        } catch {
            Log.shelf.error("Could not record icon kind: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Settles one promise exactly once: with its file, its fallback, or nothing.
    private func receive(
        _ receiver: NSFilePromiseReceiver,
        fallback: InlineImage?,
        deliver: @escaping @MainActor ([ShelfItem]) -> Void
    ) {
        let started = ContinuousClock.now
        let state = PromiseState()

        let settle: @MainActor (URL?, String) -> Void = { [weak self] url, outcome in
            guard !state.isSettled else {
                // A file that arrives after we already settled would duplicate the fallback.
                if let url {
                    Log.shelf.notice("Discarding late promise file (\(outcome, privacy: .public))")
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                }
                return
            }
            state.isSettled = true
            let elapsed = (ContinuousClock.now - started).description
            if let url {
                Log.shelf.notice("Promise delivered in \(elapsed, privacy: .public)")
                deliver([ShelfItem(url: url, origin: .materialized)])
                return
            }
            Log.shelf.error("Promise not delivered after \(elapsed, privacy: .public): \(outcome, privacy: .public)")
            if let fallback, let self, let item = try? self.materialize(fallback) {
                Log.shelf.notice("Used inline \(fallback.type.identifier, privacy: .public) fallback")
                deliver([item])
            } else {
                deliver([])
            }
        }

        let destination: URL
        do {
            destination = try storage.makeItemDirectory()
        } catch {
            settle(nil, "no destination: \(error.localizedDescription)")
            return
        }

        receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: promiseQueue) {
            url, error in
            let outcome = error.map { "error: \($0.localizedDescription)" } ?? "ok"
            Task { @MainActor in
                settle(error == nil ? url : nil, outcome)
            }
        }

        let timeout = fallback == nil ? Self.hardTimeout : Self.fallbackTimeout
        Task { @MainActor in
            try? await Task.sleep(for: timeout)
            settle(nil, "timed out after \(timeout)")
        }
    }
}

/// Whether a promise has already been resolved, shared by its completion and its timeout.
@MainActor
private final class PromiseState {
    var isSettled = false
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
