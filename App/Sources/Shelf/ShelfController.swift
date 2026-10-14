import AppKit
import ShelfCore

/// Owns one shelf: its window, its items, and the security-scoped access those items need.
@MainActor
final class ShelfController {
    static let size = NSSize(width: 180, height: 180)

    let id: UUID
    private(set) var items: [ShelfItem] = []

    /// Called once, after the shelf has closed.
    var onClose: ((ShelfController) -> Void)?

    private let panel: ShelfPanel
    private let shelfView: ShelfView
    private let ingestor: DropIngestor
    private let thumbnails: ThumbnailProvider
    private var accessTokens: [SecurityScopedAccess]
    private var isClosed = false
    private var pendingDeliveries = 0 {
        didSet { shelfView.isReceiving = pendingDeliveries > 0 }
    }

    init(
        id: UUID = UUID(),
        items: [ShelfItem] = [],
        accessTokens: [SecurityScopedAccess] = [],
        appearance: ShelfAppearance,
        ingestor: DropIngestor,
        thumbnails: ThumbnailProvider
    ) {
        self.id = id
        self.ingestor = ingestor
        self.thumbnails = thumbnails
        self.accessTokens = accessTokens
        panel = ShelfPanel(contentRect: NSRect(origin: .zero, size: Self.size))
        shelfView = ShelfView(frame: NSRect(origin: .zero, size: Self.size), appearance: appearance)
        panel.contentView = shelfView
        panel.hasShadow = !shelfView.backdropDrawsOwnShadow
        shelfView.delegate = self
        add(items)
    }

    #if DEBUG
        var debugShelfView: ShelfView? { shelfView }
    #endif

    var appearance: ShelfAppearance {
        get { shelfView.appearanceStyle }
        set { shelfView.appearanceStyle = newValue }
    }

    /// Shows the shelf centered on `point` (global screen coordinates), kept fully on screen.
    func show(centeredAt point: CGPoint) {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        var frame = NSRect(
            x: point.x - Self.size.width / 2,
            y: point.y - Self.size.height / 2,
            width: Self.size.width,
            height: Self.size.height
        )
        if let visible = screen?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        let panel = self.panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                panel.orderOut(nil)
                panel.contentView = nil
            }
        }
        accessTokens.removeAll()
        onClose?(self)
    }

    private func add(_ newItems: [ShelfItem]) {
        let existing = Set(items.map(\.url.standardizedFileURL))
        let fresh = newItems.filter { !existing.contains($0.url.standardizedFileURL) }
        guard !fresh.isEmpty else { return }
        items.append(contentsOf: fresh)
        shelfView.setItems(items)
        loadThumbnails(for: fresh)
    }

    /// Requests content previews; each appears as soon as it is ready.
    private func loadThumbnails(for newItems: [ShelfItem]) {
        let scale = panel.backingScaleFactor
        for item in newItems {
            Task { [weak self, thumbnails] in
                guard let image = await thumbnails.thumbnail(for: item.url, side: ShelfView.previewSide, scale: scale)
                else { return }
                self?.shelfView.setThumbnail(image, for: item.id)
            }
        }
    }
}

extension ShelfController: ShelfViewDelegate {
    func shelfView(_ view: ShelfView, acceptDropFrom pasteboard: NSPasteboard) -> Bool {
        ingest(from: pasteboard)
    }

    func shelfView(_ view: ShelfView, didEndDraggingItemsWith operation: NSDragOperation) {
        // Items that were moved or trashed are gone from their old location; the shelf is done.
        // Copies and links leave the originals in place, so the shelf stays for further use.
        if operation.contains(.move) || operation.contains(.delete) {
            close()
        }
    }

    func shelfViewDidRequestClose(_ view: ShelfView) {
        close()
    }
}

extension ShelfController {
    /// Adds whatever the pasteboard holds. Returns `false` if it held nothing usable.
    @discardableResult
    func ingest(from pasteboard: NSPasteboard) -> Bool {
        let offeredTypes = (pasteboard.types ?? []).map(\.rawValue).joined(separator: ", ")
        guard let content = DroppedContent.read(from: pasteboard) else {
            Log.shelf.error("Drop had no usable content. Offered types: \(offeredTypes, privacy: .public)")
            return false
        }
        Log.shelf.notice(
            "Drop accepted as \(content.kind, privacy: .public). Offered types: \(offeredTypes, privacy: .public)")

        let ingestion = ingestor.ingest(content) { [weak self] delivered in
            guard let self else { return }
            pendingDeliveries -= 1
            add(delivered)
        }
        pendingDeliveries += ingestion.pendingCount
        add(ingestion.immediate)
        return true
    }
}

extension DroppedContent {
    /// Short, privacy-safe description for logs (no paths, URLs, or text).
    fileprivate var kind: String {
        switch self {
        case .files(let urls): "\(urls.count) file(s)"
        case .promises(let receivers, let fallback): "\(receivers.count) promise(s), fallback: \(fallback != nil)"
        case .image(let image): "inline \(image.type.identifier)"
        case .webLinks(let urls): "\(urls.count) web link(s)"
        case .text: "text"
        }
    }
}
