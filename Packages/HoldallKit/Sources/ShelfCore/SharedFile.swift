import AppKit

/// A shared file that won't last, or won't open, where it is: the share extension sends what is in it and Holdall keeps
/// a copy (ADR 0019).
///
/// Photos, for one, writes what it shares into a temporary folder in its own container. The extension may read it there
/// while the share lasts; the app may not.
public struct SharedFile: Sendable {
    public let name: String
    /// What is in the file, in order. Joining the pieces of a large file takes time: not on the main thread.
    public let pieces: [Data]
    public var size: Int { pieces.reduce(0) { $0 + $1.count } }

    static let nameType = NSPasteboard.PasteboardType("io.github.imrajyavardhan12.Holdall.shared-file-name")
    /// On the first piece of all: the size of every file in the share, so that one that is missing is missed.
    static let sizesType = NSPasteboard.PasteboardType("io.github.imrajyavardhan12.Holdall.shared-file-sizes")
    static let dataType = NSPasteboard.PasteboardType("io.github.imrajyavardhan12.Holdall.shared-file-data")

    /// A pasteboard takes at most 256 MB in one item (measured on macOS 27), so a larger file crosses in pieces.
    public static let pieceSize = 64 * 1024 * 1024

    /// Most a share may hold: it crosses in memory.
    public static let shareLimit = 500 * 1024 * 1024

    /// Part of a share is missing, or it is over the limit.
    public struct Incomplete: Error {}

    public init(name: String, data: Data) {
        self.init(name: name, pieces: [data])
    }

    init(name: String, pieces: [Data]) {
        self.name = name
        self.pieces = pieces
    }

    /// Whether `url` is in a temporary folder, or in one macOS keeps for one app. Goes by the path alone.
    public static func needsCopy(_ url: URL) -> Bool {
        let path = Duplicates.comparablePath(of: url)
        return isPrivate(url) || path.hasPrefix("/tmp/") || path.hasPrefix("/var/folders/")
            || path.contains("/Library/Caches/")
    }

    /// Whether `url` is in a folder macOS keeps for one app, an app's container or a photo library: shared from there,
    /// the file itself is no use to Holdall. Goes by the path alone.
    public static func isPrivate(_ url: URL) -> Bool {
        let path = Duplicates.comparablePath(of: url)
        return path.contains("/Library/Containers/") || path.contains("/Library/Group Containers/")
            || path.contains(".photoslibrary/")
    }

    /// Why files can't be copied, when the files themselves are of no use either.
    public enum Refusal: Error { case tooLarge, unreadable }

    /// Reads `urls` to send what is in them. Takes time: not on the main thread.
    /// - Returns: `nil` when they can't all be copied, as a folder can't, but the files themselves will do.
    public static func copies(of urls: [URL], limit: Int = shareLimit) throws -> [SharedFile]? {
        let sizes = urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            return values?.isRegularFile == true ? values?.fileSize : nil
        }
        let isReadable = sizes.count == urls.count
        if isReadable, sizes.reduce(0, +) <= limit {
            return try urls.map { SharedFile(name: $0.lastPathComponent, data: try Data(contentsOf: $0)) }
        }
        guard urls.contains(where: isPrivate) else { return nil }
        throw isReadable ? Refusal.tooLarge : .unreadable
    }

    /// Puts `files` on `pasteboard`, in order, replacing what it holds.
    public static func write(
        _ files: [SharedFile], to pasteboard: NSPasteboard, pieceSize: Int = Self.pieceSize
    ) -> Bool {
        pasteboard.clearContents()
        var sizes: String? = files.map { String($0.size) }.joined(separator: ",")
        for file in files {
            for (index, piece) in file.pieces(of: pieceSize).enumerated() {
                let item = NSPasteboardItem()
                if let declared = sizes.take() { item.setString(declared, forType: sizesType) }
                // Only a file's first piece has its name.
                if index == 0 { item.setString(file.name, forType: nameType) }
                item.setData(piece, forType: dataType)
                guard pasteboard.writeObjects([item]) else {
                    pasteboard.clearContents()
                    return false
                }
            }
        }
        return true
    }

    /// At least one, for an empty file.
    private func pieces(of size: Int) -> [Data] {
        let cut = pieces.flatMap { piece in
            stride(from: 0, to: piece.count, by: size).map { Data(piece.dropFirst($0).prefix(size)) }
        }
        return cut.isEmpty ? [Data()] : cut
    }

    /// Whether `pasteboard` holds files sent this way, without reading them.
    public static func areOn(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.types?.contains(nameType) == true
    }

    /// The files on `pasteboard`, every one whole.
    public static func read(from pasteboard: NSPasteboard, limit: Int = shareLimit) throws -> [SharedFile] {
        let items = pasteboard.pasteboardItems ?? []
        let declared = items.first?.string(forType: sizesType)?.split(separator: ",") ?? []
        let sizes = declared.compactMap { Int($0) }
        guard sizes.allSatisfy({ 0...limit ~= $0 }), sizes.reduce(0, +) <= limit else { throw Incomplete() }
        var files: [(name: String, pieces: [Data])] = []
        // Any app can write here: what arrives is held to what was declared, piece by piece.
        var left = sizes.reduce(0, +)
        for item in items {
            // Gone once someone else has written to the pasteboard.
            guard let data = item.data(forType: dataType), data.count <= left else { throw Incomplete() }
            left -= data.count
            if let name = item.string(forType: nameType) {
                files.append((name, [data]))
            } else if files.isEmpty {
                throw Incomplete()
            } else {
                files[files.count - 1].pieces.append(data)
            }
        }
        let read = files.map { SharedFile(name: $0.name, pieces: $0.pieces) }
        guard !read.isEmpty, read.map(\.size) == sizes else { throw Incomplete() }
        return read
    }
}
