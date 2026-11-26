import Foundation
import UniformTypeIdentifiers

/// Copies, moves and trashes the user's files for an action (ADR 0021), one item at a time, never overwriting
/// anything. Blocking: run it off the main thread.
public enum FileTransfer {
    public enum Mode: Sendable {
        case copy
        case move
    }

    /// What happened to one item.
    public enum Outcome: Equatable, Sendable {
        /// Done: where the item (or its copy) is now. `nil` after Move to Trash when the Trash didn't say.
        case done(URL?)
        /// Not attempted, for this reason.
        case skipped(String)
        /// Attempted and refused, for this reason.
        case failed(String)
        /// Not reached: the action was stopped first.
        case stopped
    }

    /// Copies or moves each of `sources` into `folder`, under its own name or the first free one after it
    /// (`FileNaming`). A program is skipped (`programRefusal`). Moving an item to the folder it's in leaves it.
    public static func transfer(
        _ sources: [URL], to folder: URL, mode: Mode, cancellation: Cancellation = .never,
        fileManager: FileManager = .default
    ) -> [Outcome] {
        sources.map { source in
            guard !cancellation.isCancelled else { return .stopped }
            if isInside(folder, source) { return .skipped("A folder can't go inside itself") }
            // Between volumes a move is a copy (and a delete): every file in a folder is written anew, and marked.
            let checkedAs = mode == .move && !isOnSameVolume(source, folder) ? Mode.copy : mode
            if let refusal = programRefusal(for: source, mode: checkedAs, cancellation: cancellation) {
                return .skipped(refusal)
            }
            // Looking into a large folder can be stopped part-way, saying nothing about it.
            guard !cancellation.isCancelled else { return .stopped }
            if mode == .move, isSameFolder(source.deletingLastPathComponent(), folder) { return .done(source) }
            return place(source, in: folder, mode: mode, fileManager: fileManager)
        }
    }

    /// Moves each of `items` to the Trash with `trash`, which returns where it went.
    public static func trash(
        _ items: [URL], cancellation: Cancellation = .never,
        with trash: (URL) throws -> URL? = { url in
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            return result as URL?
        }
    ) -> [Outcome] {
        items.map { item in
            guard !cancellation.isCancelled else { return .stopped }
            do {
                return .done(try trash(item))
            } catch {
                return .failed(reason(for: error, verb: "moved to the Trash"))
            }
        }
    }

    /// Places `source` in `folder` under a free name. A copy is written under a hidden name of its own first, so what
    /// a copy that failed leaves behind is certainly its own. Either is then renamed to a free name only if that name
    /// is still free (`rename(_:to:)`), so nothing is replaced. Another app can take a name between looking and
    /// placing: the next free one is tried.
    private static func place(_ source: URL, in folder: URL, mode: Mode, fileManager: FileManager) -> Outcome {
        let verb = mode == .copy ? "copied" : "moved"
        let placed: URL
        if mode == .copy {
            placed = folder.appendingPathComponent(".Holdall copy \(UUID().uuidString)")
            do {
                try fileManager.copyItem(at: source, to: placed)
            } catch {
                try? fileManager.removeItem(at: placed)
                return .failed(reason(for: error, verb: verb))
            }
        } else {
            placed = source
        }
        var taken: Set<String> = []
        for _ in 0..<5 {
            let name = FileNaming.unoccupied(source.lastPathComponent) { candidate in
                taken.contains(candidate)
                    || fileManager.fileExists(atPath: folder.appendingPathComponent(candidate).path)
            }
            let target = folder.appendingPathComponent(name)
            do {
                try rename(placed, to: target, fileManager: fileManager)
                return .done(target)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                taken.insert(name)
            } catch {
                if mode == .copy { try? fileManager.removeItem(at: placed) }
                return .failed(reason(for: error, verb: verb))
            }
        }
        if mode == .copy { try? fileManager.removeItem(at: placed) }
        return .failed("Its name kept being taken")
    }

    /// Renames `from` to `to` only if nothing is at `to`: a copy into place, or a move. `RENAME_EXCL` does that in one
    /// step where the volume supports it. Otherwise `FileManager`'s move takes over: it looks first and refuses an
    /// existing file, leaving only a moment for another app to take the name, and it moves between volumes (by
    /// copying) and says why a move can't be made.
    private static func rename(_ from: URL, to: URL, fileManager: FileManager) throws {
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) != 0 else { return }
        // FAT and exFAT drives and some network shares refuse the flag; another volume, or no permission, can't rename.
        guard errno != EEXIST else { throw CocoaError(.fileWriteFileExists) }
        try fileManager.moveItem(at: from, to: to)
    }

    /// Whether `folder` is `item` or inside it: copying or moving a folder there would never end, or fail. Compared by
    /// file identity, walking up from `folder`, so the letter case of a path or another way to the same folder
    /// (`/System/Volumes/Data/…`) doesn't hide it. A symbolic link is copied or moved as a link, never into itself.
    static func isInside(_ folder: URL, _ item: URL) -> Bool {
        // Only a folder holds anything: a file needs no walk up (each step asks the disk, slow on a network volume).
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard let values = try? item.resourceValues(forKeys: keys), values.isSymbolicLink != true,
            values.isDirectory == true, let identity = values.fileResourceIdentifier
        else { return false }
        // The folder and each folder above it, from its own path's components: as many as it has, no more. (Walking up
        // with `deletingLastPathComponent` never ends: above "/" it gives "/..", "/../..", …)
        let components = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        for count in stride(from: components.count, through: 1, by: -1) {
            let ancestor = URL(fileURLWithPath: NSString.path(withComponents: Array(components.prefix(count))))
            if let other = try? ancestor.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
                other.isEqual(identity)
            {
                return true
            }
        }
        return false
    }

    /// Whether `a` and `b` are one folder, by file identity: one path may differ in case, or go through
    /// `/System/Volumes/Data`. By path when either can't be looked at.
    static func isSameFolder(_ a: URL, _ b: URL) -> Bool {
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let first = try? a.resourceValues(forKeys: key).fileResourceIdentifier,
            let second = try? b.resourceValues(forKeys: key).fileResourceIdentifier
        else { return a.standardizedFileURL.path == b.standardizedFileURL.path }
        return first.isEqual(second)
    }

    /// Whether `a` and `b` are on the same volume. Unknown counts as not, which only means a closer look.
    static func isOnSameVolume(_ a: URL, _ b: URL) -> Bool {
        guard let first = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier,
            let second = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        else { return false }
        return first.isEqual(second)
    }

    /// Why `url` mustn't be copied or moved, if it mustn't (ADR 0021): the sandbox marks what Holdall writes as
    /// quarantined, and Gatekeeper then stops a program. Moving within a volume marks only the item moved, so a folder
    /// is looked into only when copied (or moved to another volume, which copies).
    public static func programRefusal(for url: URL, mode: Mode, cancellation: Cancellation = .never) -> String? {
        if isProgram(url) { return ActionAvailability.programReason }
        guard mode == .copy, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
            let entries = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: [.contentTypeKey, .isRegularFileKey, .fileSizeKey])
        else { return nil }
        var looked = 0
        for case let entry as URL in entries {
            looked += 1
            if looked.isMultiple(of: 256), cancellation.isCancelled { return nil }
            if isProgram(entry) { return "It holds apps or tools, which are copied in Finder" }
            if isPackage(entry) { entries.skipDescendants() }
        }
        return nil
    }

    /// An app or other bundle that runs, a Mach-O file, or a file Terminal opens and runs.
    static func isProgram(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey])
        if let type = values?.contentType, type.conforms(to: .application) || type.conforms(to: .bundle) {
            return true
        }
        guard values?.isRegularFile == true else { return false }
        if ["command", "tool"].contains(url.pathExtension.lowercased()) { return true }
        return isMachO(url)
    }

    private static func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .package) ?? false
    }

    /// Mach-O files (thin and universal) begin with one of these, read as a big-endian number.
    static let machOMagics: Set<UInt32> = [
        0xFEED_FACE, 0xFEED_FACF, 0xCEFA_EDFE, 0xCFFA_EDFE, 0xCAFE_BABE, 0xBEBA_FECA,
    ]

    private static func isMachO(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 4), bytes.count == 4 else { return false }
        return machOMagics.contains(bytes.reduce(0) { $0 << 8 | UInt32($1) })
    }

    /// A short reason for a failure, without the file's name or path.
    static func reason(for error: Error, verb: String) -> String {
        switch (error as? CocoaError)?.code {
        case .fileWriteNoPermission?: "Holdall can only read it"
        case .fileReadNoPermission?: "Holdall isn't allowed to open it"
        case .fileNoSuchFile?, .fileReadNoSuchFile?: "It's no longer there"
        case .fileWriteOutOfSpace?: "The disk is full"
        case .fileWriteVolumeReadOnly?: "Its disk is read-only"
        default: "It couldn't be \(verb)"
        }
    }
}

/// Free names for files placed in a folder.
public enum FileNaming {
    /// `name`, or the first of "name 2", "name 3"… (before the extension, as Finder numbers copies) that
    /// `isTaken` says is free.
    public static func unoccupied(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let (base, suffix) = split(name)
        for number in 2..<10_000 {
            let candidate = "\(base) \(number)\(suffix)"
            if !isTaken(candidate) { return candidate }
        }
        return "\(base) \(UUID().uuidString)\(suffix)"
    }

    /// A name's base and its extension with the dot. A name that only starts with a dot has no extension.
    static func split(_ name: String) -> (base: String, suffix: String) {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, name.count > ext.count + 1 else { return (name, "") }
        return (String(name.dropLast(ext.count + 1)), "." + ext)
    }
}
