import Foundation

/// Rules for renaming a shelf item's file.
///
/// Names follow what Finder accepts, with two deliberate restrictions: a name may not start with a
/// period (the file would vanish from Finder), and the original extension is always kept, so a
/// renamed item still opens in the same app. Typing a different extension appends the original one
/// (`Beach.jpg` for a PNG becomes `Beach.jpg.png`); a different spelling of the same extension is kept.
public enum FileRename {
    public enum Failure: Error, Equatable, Sendable {
        case empty
        /// `.` and `..` name directories, not files.
        case reserved
        /// Slashes, colons and control characters.
        case invalidCharacter
        /// The name starts with a period.
        case hidden
        /// Longer than the 255 bytes a file name may take on disk.
        case tooLong
        /// The file belongs to the user, not to Holdall, so Holdall won't rename it.
        case notOwned
        /// Another file in the same folder already has the name.
        case nameTaken
    }

    static let maximumByteCount = 255

    /// The file name to use when the user types `proposed` for a file currently named `original`.
    public static func resolvedName(proposed: String, original: String) throws(Failure) -> String {
        var name = proposed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw .empty }
        guard name != ".", name != ".." else { throw .reserved }
        let forbidden = CharacterSet(charactersIn: "/:").union(.controlCharacters).union(.newlines)
        guard name.rangeOfCharacter(from: forbidden) == nil else { throw .invalidCharacter }
        guard !name.hasPrefix(".") else { throw .hidden }

        let originalExtension = (original as NSString).pathExtension
        let proposedExtension = (name as NSString).pathExtension
        if !originalExtension.isEmpty, proposedExtension.lowercased() != originalExtension.lowercased() {
            name += "." + originalExtension
        }
        guard name.utf8.count <= maximumByteCount else { throw .tooLong }
        return name
    }

    /// The text to edit when renaming: the name as shown when that is the file name without its
    /// extension (a hidden extension stays hidden, and `resolvedName` puts it back), otherwise the
    /// file name itself.
    public static func editableName(fileName: String, displayName: String) -> String {
        displayName == (fileName as NSString).deletingPathExtension ? displayName : fileName
    }

    /// The part of `name` before its extension, as a range for selecting it in a text field.
    public static func baseNameRange(of name: String) -> NSRange {
        NSRange(location: 0, length: (name as NSString).deletingPathExtension.utf16.count)
    }
}

extension ItemStorage {
    /// Renames a file this storage created and returns its new URL.
    ///
    /// Only owned files are renamed: files the user dropped in stay exactly as they are. An owned file sits in
    /// its own directory, alone or with the other files of the same drop (one promise can deliver several), so the
    /// new name can collide with the file itself (a change of letter case on a case-insensitive volume), with one of
    /// those, or with something placed there by hand.
    public func rename(_ url: URL, to proposedName: String) throws -> URL {
        guard owns(url) else { throw FileRename.Failure.notOwned }
        let name = try FileRename.resolvedName(proposed: proposedName, original: url.lastPathComponent)
        guard name != url.lastPathComponent else { return url }

        let fileManager = FileManager.default
        let destination = url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
        guard fileManager.fileExists(atPath: destination.path) else {
            try fileManager.moveItem(at: url, to: destination)
            return destination
        }
        guard try Self.isSameFile(url, destination) else { throw FileRename.Failure.nameTaken }

        // A case-only change: the destination "exists" because it is this file. Go through a temporary name.
        let intermediate = url.deletingLastPathComponent().appendingPathComponent(".rename-\(UUID().uuidString)")
        try fileManager.moveItem(at: url, to: intermediate)
        do {
            try fileManager.moveItem(at: intermediate, to: destination)
        } catch {
            try? fileManager.moveItem(at: intermediate, to: url)
            throw error
        }
        return destination
    }

    private static func isSameFile(_ first: URL, _ second: URL) throws -> Bool {
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        let a = try first.resourceValues(forKeys: key).fileResourceIdentifier
        let b = try second.resourceValues(forKeys: key).fileResourceIdentifier
        guard let a, let b else { return false }
        return a.isEqual(b)
    }
}
