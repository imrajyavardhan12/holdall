import AppKit
import QuickLookThumbnailing
import ShelfCore
import UniformTypeIdentifiers

/// Pictures of files for the pile and the item list: a content preview (photos, PDFs, videos, documents) from Quick
/// Look, or the file's own icon when it has none.
///
/// Nothing here asks the disk on the main thread: a file on a server that went away would stall every shelf. What
/// shows at once (`image(for:side:scale:)`) is the last picture made for the file, or the icon of the kind its name
/// says; the file is read (`load`) through ``VolumeReads``, and its picture replaces that once made. Recent pictures are
/// kept by path, size and screen (`ThumbnailCache`) with when the file last changed, so reopening a shelf shows them at
/// once and only files that changed are made again (ADR 0022).
@MainActor
final class ThumbnailProvider {
    struct Picture {
        let image: NSImage
        let isPreview: Bool
        /// What was shown before, or the kind's icon, because the file couldn't be read: worth asking again later.
        var isStandIn = false
    }

    private let cache = ThumbnailCache()
    /// Files' own icons, apart from previews: a mix of files would otherwise push out the previews the cache is for.
    private let icons = ThumbnailCache(byteLimit: 4 * 1024 * 1024)
    private let reads: VolumeReads
    /// The last look read of each file, for what must be known without asking the disk: whether an entry is a folder.
    private var looks: [String: FileLook] = [:]
    private static let lookLimit = 20_000
    /// Icons of kinds of file, by type and size.
    private var kindIcons: [String: NSImage] = [:]
    /// Quick Look requests on their way, by load, so a cancelled load can cancel its request from the main actor.
    private var requests: [UUID: QLThumbnailGenerator.Request] = [:]

    init() {
        #if DEBUG
            reads = VolumeReads(
                lane: .fileLooks, volume: { DebugHangingVolume.volume(of: $0) ?? VolumeKey.of($0) },
                pause: { DebugHangingVolume.pause(reading: $0) })
        #else
            reads = VolumeReads(lane: .fileLooks)
        #endif
    }

    // MARK: Without the disk

    /// What to show for the file now: the last picture made for it at this size, else the icon of the kind it is.
    /// `isFolder`, when known otherwise, picks that.
    func image(for url: URL, side: CGFloat, scale: CGFloat, isFolder: Bool? = nil) -> Picture {
        if let made = made(ThumbnailCache.key(path: url.path, side: side, scale: scale)) {
            return Picture(image: made.image, isPreview: made.isPreview)
        }
        let isFolder = isFolder ?? knownLook(of: url)?.isFolder
        return Picture(image: kindIcon(for: url, isFolder: isFolder, side: side), isPreview: false)
    }

    private func made(_ key: String) -> ThumbnailCache.Entry? {
        cache.entry(forKey: key) ?? icons.entry(forKey: key)
    }

    /// Whether reads of the volume `url` is on are held back because it stopped answering.
    func isHeldBack(_ url: URL) -> Bool {
        reads.isUnresponsive(at: url)
    }

    /// Moves any queued off-screen read for `url` ahead of other off-screen reads without cancelling Quick Look work
    /// that has already started.
    func promote(_ url: URL) {
        reads.promote(url)
    }

    /// The file's look as last read, if it was.
    func knownLook(of url: URL) -> FileLook? {
        looks[url.path]
    }

    func displayName(for url: URL) -> String {
        knownLook(of: url)?.displayName ?? ShelfItem.displayName(of: url)
    }

    /// The icon Finder shows for files of this kind, by name alone, sized for a `side`-point view. Unknown whether
    /// it is a folder, an item without an extension is taken for one: on a shelf, it usually is.
    func kindIcon(for url: URL, isFolder: Bool?, side: CGFloat) -> NSImage {
        let pathExtension = url.pathExtension.lowercased()
        let type: UTType =
            if isFolder == true || (isFolder == nil && pathExtension.isEmpty) {
                .folder
            } else {
                UTType(filenameExtension: pathExtension).flatMap { $0.isDynamic ? nil : $0 } ?? .data
            }
        let key = "\(type.identifier)|\(side)"
        if let icon = kindIcons[key] { return icon }
        // A copy: the workspace may hand out a shared image, and the pile and the list size it differently.
        let icon = NSWorkspace.shared.icon(for: type).copy() as? NSImage ?? NSImage()
        icon.size = NSSize(width: side, height: side)
        kindIcons[key] = icon
        return icon
    }

    // MARK: From the disk

    /// Reads the file's look, waiting as long as its volume doesn't answer. `nil` when it isn't there, can't be read,
    /// or the caller was cancelled.
    func look(of url: URL, urgency: VolumeReads.Urgency = .now) async -> FileLook? {
        guard let look = try? await reads.read(url, urgency: urgency, { try FileLook.read($0) }) else { return nil }
        if looks.count >= Self.lookLimit { looks.removeAll(keepingCapacity: true) }
        looks[url.path] = look
        return look
    }

    /// Makes the file's picture: its content preview, or its own icon when it has none. Waits as long as its volume
    /// doesn't answer; `nil` only when cancelled first. A picture made since the file last changed is returned as it
    /// is.
    func load(_ url: URL, side: CGFloat, scale: CGFloat, urgency: VolumeReads.Urgency = .now) async -> Picture? {
        let key = ThumbnailCache.key(path: url.path, side: side, scale: scale)
        let look = await look(of: url, urgency: urgency)
        guard !Task.isCancelled else { return nil }
        guard let look else {
            // Not there, or its volume can't be reached: keep showing what was made before.
            let shown = image(for: url, side: side, scale: scale)
            return Picture(image: shown.image, isPreview: shown.isPreview, isStandIn: true)
        }
        if let made = made(key), let changed = look.changed, made.changed == changed {
            return Picture(image: made.image, isPreview: made.isPreview)
        }
        let pixels = CGFloat(side * scale)
        var picture: (pixels: CGImage, isPreview: Bool)?
        switch look.customIcon {
        case .icon:
            // A site badge Holdall drew is an icon: Quick Look would return it as if it were content.
            break
        case .preview:
            // A link's preview image, stored as its icon. Quick Look only returns a small copy of it.
            picture = await read(url, urgency) { Self.icon(of: $0, pixels: pixels).map(ImageTrimming.trimmed) }
                .map { ($0, true) }
        case nil:
            picture = await quickLookThumbnail(of: url, side: side, scale: scale).map { ($0, true) }
        }
        guard !Task.isCancelled else { return nil }
        if picture == nil {
            // Quick Look's icons leave out icons set on files, such as the badges Holdall draws on links (measured):
            // the workspace's are read like the rest of the file, since they come from it.
            picture = await read(url, urgency) { Self.icon(of: $0, pixels: pixels) }.map { ($0, false) }
        }
        guard !Task.isCancelled else { return nil }
        guard let picture else {
            return Picture(image: kindIcon(for: url, isFolder: look.isFolder, side: side), isPreview: false)
        }
        let image = NSImage(
            cgImage: picture.pixels,
            size: NSSize(width: CGFloat(picture.pixels.width) / scale, height: CGFloat(picture.pixels.height) / scale))
        let entry = ThumbnailCache.Entry(image: image, isPreview: picture.isPreview, changed: look.changed)
        // One picture per file and size: a preview that became an icon, or the other way, leaves the other cache.
        (picture.isPreview ? cache : icons).insert(entry, pixels: picture.pixels, forKey: key)
        (picture.isPreview ? icons : cache).removeEntry(forKey: key)
        return Picture(image: image, isPreview: picture.isPreview)
    }

    private func read<T: Sendable>(
        _ url: URL, _ urgency: VolumeReads.Urgency, _ read: @escaping @Sendable (URL) -> T?
    ) async -> T? {
        (try? await reads.read(url, urgency: urgency, read)) ?? nil
    }

    /// The icon the workspace shows for the file, as a bitmap of `pixels` a side. Reads the file: call it through
    /// `reads`. The workspace's icons may be made off the main thread; only the bitmap comes back.
    private nonisolated static func icon(of url: URL, pixels: CGFloat) -> CGImage? {
        var rect = NSRect(x: 0, y: 0, width: pixels, height: pixels)
        return NSWorkspace.shared.icon(forFile: url.path).cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// A content thumbnail from Quick Look, or `nil` when the file has none (Quick Look would only return its generic
    /// icon). Quick Look reads the file in a process of its own and answers when it can.
    private func quickLookThumbnail(of url: URL, side: CGFloat, scale: CGFloat) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: scale,
            representationTypes: .thumbnail
        )
        #if DEBUG
            Self.debugRequestsRunning += 1
            defer { Self.debugRequestsRunning -= 1 }
        #endif
        // A preview scrolled far past is cancelled (`PreviewKeeping`), and so is Quick Look's work on it, which then
        // answers with an error: scrolling through thousands of pictures makes only the previews it stops at.
        let id = UUID()
        return await withTaskCancellationHandler {
            requests[id] = request
            defer { requests[id] = nil }
            return await withCheckedContinuation { continuation in
                // Quick Look may answer on any queue: `@Sendable`, so it isn't main-actor isolated (a Swift 6 trap).
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable representation, _ in
                    continuation.resume(returning: representation?.cgImage)
                }
            }
        } onCancel: {
            // From any thread, so only the load's ID crosses over: Quick Look's types aren't Sendable in every SDK
            // this builds with. A load cancelled before it asked finds its request here once it has.
            Task { @MainActor [weak self] in self?.cancelRequest(id) }
        }
    }

    private func cancelRequest(_ id: UUID) {
        guard let request = requests[id] else { return }
        #if DEBUG
            Self.debugRequestsCancelled += 1
        #endif
        QLThumbnailGenerator.shared.cancel(request)
    }

    #if DEBUG
        /// Quick Look requests made and not yet answered, by every provider: a cancelled one that is never answered
        /// stays counted.
        static var debugRequestsRunning = 0
        /// Quick Look requests cancelled while on their way.
        static var debugRequestsCancelled = 0

    #endif
}
