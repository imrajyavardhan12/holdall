import Foundation

/// Which files in a watched folder are new and done arriving (ADR 0020), from successive listings of it. Pure: the
/// listings and the times they were made are inputs, as with shake detection.
///
/// A file is new when it wasn't there when watching began. It is done arriving when two looks at least
/// `settlingTime` apart found it unchanged: a folder's events say an entry appeared, not that its writer finished,
/// and a download or a copy grows without a word. Hidden files and partial downloads are never taken; a finished
/// download is renamed to its real name, and is taken under that.
public struct FolderWatch: Sendable {
    /// A folder entry as a listing finds it.
    public struct Entry: Equatable, Sendable {
        public var name: String
        /// `nil` for a folder.
        public var size: Int64?
        public var modified: Date?

        public init(name: String, size: Int64?, modified: Date?) {
            self.name = name
            self.size = size
            self.modified = modified
        }
    }

    /// How long a new file must stay the same before it is taken, in seconds.
    public static let settlingTime: TimeInterval = 1

    private struct Arriving: Sendable {
        var entry: Entry
        var changedAt: TimeInterval
    }

    /// Names there when watching began, or taken since: never taken (again) while they stay.
    private var known: Set<String>
    private var arriving: [String: Arriving] = [:]

    /// Starts watching a folder that holds `existing`, which is left alone.
    public init(existing: [Entry]) {
        known = Set(existing.map(\.name))
    }

    /// Whether a new file is still arriving: the folder needs another look after `settlingTime`, as a file that
    /// grows doesn't change the folder.
    public var isWaiting: Bool { !arriving.isEmpty }

    /// Give a transient metadata failure a few quick retries. If every remaining file has been stable
    /// for five seconds, don't keep listing the entire folder every second for one unreadable file.
    public func nextLookDelay(at time: TimeInterval) -> Duration? {
        guard isWaiting else { return nil }
        let recent = arriving.values.contains { time - $0.changedAt < 5 * Self.settlingTime }
        return recent ? .seconds(Self.settlingTime) : .seconds(60)
    }

    /// The new files not yet taken.
    public var arrivingNames: Set<String> { Set(arriving.keys) }

    /// Treats `names` as new even though the folder holds them now: files that were arriving, or being handed on,
    /// when the folder moved and watching had to start again.
    public mutating func expect(_ names: Set<String>) {
        known.subtract(names)
    }

    /// Takes in a listing made at `time` (seconds, on any steady clock) and returns the names, sorted, of the files
    /// that settled and matched the rules. A nil decision (metadata unavailable) leaves the file pending.
    public mutating func look(
        at listing: [Entry], time: TimeInterval, matches: (String) -> Bool? = { _ in true }
    ) -> [String] {
        let present = Set(listing.map(\.name))
        // Gone: a file of that name arriving later is a new one.
        known.formIntersection(present)
        arriving = arriving.filter { present.contains($0.key) }
        var settled: [String] = []
        for entry in listing where !known.contains(entry.name) && Self.mayTake(entry.name) {
            guard var seen = arriving[entry.name] else {
                arriving[entry.name] = Arriving(entry: entry, changedAt: time)
                continue
            }
            if seen.entry != entry {
                seen.entry = entry
                seen.changedAt = time
                arriving[entry.name] = seen
            } else if time - seen.changedAt >= Self.settlingTime, let take = matches(entry.name) {
                if take { settled.append(entry.name) }
                known.insert(entry.name)
                arriving[entry.name] = nil
            }
        }
        return settled.sorted()
    }

    /// Names browsers give a download until it is finished.
    private static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial"]

    /// Whether a file of this name may be taken: not hidden, not Finder's custom icon file, not a partial download.
    public static func mayTake(_ name: String) -> Bool {
        guard !name.hasPrefix("."), name != "Icon\r" else { return false }
        return !partialExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// What is in `folder` now, not looking into subfolders. Reads the disk: off the main thread (`BlockingIO`).
    public static func listing(of folder: URL) throws -> [Entry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
            .map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDirectory = values?.isDirectory ?? false
                return Entry(
                    name: url.lastPathComponent, size: isDirectory ? nil : values?.fileSize.map(Int64.init),
                    modified: values?.contentModificationDate)
            }
    }
}
