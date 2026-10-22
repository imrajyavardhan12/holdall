import Foundation

/// Reads folders for the item list: their visible children and their size on disk.
public enum FolderContents {
    /// The visible items directly inside `directory`, sorted the way Finder sorts names
    /// (case-insensitive, numbers by value: "file 2" before "File 10").
    public static func children(of directory: URL) throws -> [URL] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        return urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// Size in bytes of a file, or of everything inside a folder (hidden files included), as Finder
    /// reports it. Symbolic links count as nothing and are not followed.
    ///
    /// Large folders take a while: call it off the main thread. It stops with `CancellationError` once
    /// `cancellation` says so.
    public static func totalSize(of url: URL, cancellation: Cancellation) throws -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        let values = try url.resourceValues(forKeys: keys)
        if values.isSymbolicLink == true { return 0 }
        guard values.isDirectory == true else { return Int64(values.fileSize ?? 0) }

        guard
            let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true })
        else { return 0 }
        var total: Int64 = 0
        for case let child as URL in enumerator {
            try cancellation.checkCancellation()
            guard let childValues = try? child.resourceValues(forKeys: keys), childValues.isRegularFile == true,
                childValues.isSymbolicLink != true
            else { continue }
            total += Int64(childValues.fileSize ?? 0)
        }
        return total
    }
}
