import Foundation

/// Pure planner for renaming multiple Holdall-created shelf items at once (ADR 0006, ADR 0021).
///
/// Operates strictly on filenames in memory with zero disk I/O. Every proposed name is validated with
/// ``FileRename/resolvedName(proposed:original:)`` so original extensions stay intact and Finder-unsafe
/// names are rejected before any file is touched.
public enum BatchRename {
    public enum Position: Hashable, Sendable {
        case beforeName
        case afterName
    }

    public enum Rule: Equatable, Sendable {
        case replace(find: String, with: String, caseSensitive: Bool = false)
        case addText(String, position: Position)
        case format(baseName: String, startNumber: Int = 1, separator: String = " ")
    }

    public struct Input: Equatable, Sendable {
        public let id: UUID
        public let fileName: String
        public let displayName: String
        /// Parent directory path used only to detect intra-batch collisions within the same folder.
        public let directoryPath: String

        public init(id: UUID = UUID(), fileName: String, displayName: String? = nil, directoryPath: String = "") {
            self.id = id
            self.fileName = fileName
            self.displayName = displayName ?? fileName
            self.directoryPath = directoryPath
        }
    }

    public enum Status: Equatable, Sendable {
        case unchanged
        case rename(to: String, displayName: String)
        case invalid(FileRename.Failure)
    }

    public struct Entry: Equatable, Sendable {
        public let id: UUID
        public let originalFileName: String
        public let originalDisplayName: String
        public let status: Status
    }

    public struct Plan: Equatable, Sendable {
        public let entries: [Entry]

        public var changedCount: Int {
            entries.count {
                if case .rename = $0.status { true } else { false }
            }
        }

        public var invalidCount: Int {
            entries.count {
                if case .invalid = $0.status { true } else { false }
            }
        }

        public var canApply: Bool {
            changedCount > 0 && invalidCount == 0
        }
    }

    /// Computes the full rename preview and detects same-directory collisions across the batch.
    public static func plan(for inputs: [Input], rule: Rule) -> Plan {
        let startNumber: Int
        let padWidth: Int
        if case .format(_, let start, _) = rule {
            startNumber = max(0, start)
            let maxNumber = startNumber + max(0, inputs.count - 1)
            padWidth = max(2, String(maxNumber).count)
        } else {
            startNumber = 1
            padWidth = 2
        }

        struct Draft {
            let input: Input
            let targetFileName: String?
            var status: Status
        }

        var drafts: [Draft] = []
        drafts.reserveCapacity(inputs.count)

        for (index, input) in inputs.enumerated() {
            let fileName = input.fileName
            let ext = (fileName as NSString).pathExtension
            let stem = ext.isEmpty ? fileName : (fileName as NSString).deletingPathExtension
            let hidesExtension = !ext.isEmpty && input.displayName == stem

            let proposedStem: String? =
                switch rule {
                case .replace(let find, let replacement, let caseSensitive):
                    if find.isEmpty {
                        nil
                    } else {
                        stem.replacingOccurrences(
                            of: find, with: replacement,
                            options: caseSensitive ? [] : [.caseInsensitive])
                    }
                case .addText(let text, let position):
                    if text.isEmpty {
                        nil
                    } else {
                        switch position {
                        case .beforeName: text + stem
                        case .afterName: stem + text
                        }
                    }
                case .format(let baseName, _, let separator):
                    formatStem(
                        baseName: baseName, number: startNumber + index, padWidth: padWidth, separator: separator)
                }

            guard let proposedStem else {
                drafts.append(Draft(input: input, targetFileName: fileName, status: .unchanged))
                continue
            }

            let candidate: String
            if proposedStem.trimmingCharacters(in: .whitespaces).isEmpty {
                candidate = ""
            } else if ext.isEmpty {
                candidate = proposedStem
            } else {
                candidate = "\(proposedStem).\(ext)"
            }

            do {
                let resolved = try FileRename.resolvedName(proposed: candidate, original: fileName)
                if resolved == fileName {
                    drafts.append(Draft(input: input, targetFileName: fileName, status: .unchanged))
                } else {
                    let display = hidesExtension ? (resolved as NSString).deletingPathExtension : resolved
                    drafts.append(
                        Draft(
                            input: input, targetFileName: resolved,
                            status: .rename(to: resolved, displayName: display)))
                }
            } catch {
                drafts.append(Draft(input: input, targetFileName: nil, status: .invalid(error)))
            }
        }

        // Detect case-insensitive collisions among items sharing the same directory.
        struct FolderKey: Hashable {
            let directory: String
            let loweredName: String
        }
        var occupants: [FolderKey: [Int]] = [:]
        for (index, draft) in drafts.enumerated() {
            guard let target = draft.targetFileName else { continue }
            let key = FolderKey(directory: draft.input.directoryPath, loweredName: target.lowercased())
            occupants[key, default: []].append(index)
        }
        for indices in occupants.values where indices.count > 1 {
            for index in indices {
                if case .rename = drafts[index].status {
                    drafts[index].status = .invalid(.nameTaken)
                }
            }
        }

        return Plan(
            entries: drafts.map {
                Entry(
                    id: $0.input.id,
                    originalFileName: $0.input.fileName,
                    originalDisplayName: $0.input.displayName,
                    status: $0.status)
            })
    }

    /// Short, user-facing explanation for a validation failure in the preview table.
    public static func reason(for failure: FileRename.Failure) -> String {
        switch failure {
        case .empty: "Name can’t be empty"
        case .reserved: "Reserved name"
        case .invalidCharacter: "Contains / or :"
        case .hidden: "Can’t start with a period"
        case .tooLong: "Name is too long"
        case .notOwned: ActionAvailability.renameReason
        case .nameTaken: "Duplicate name in folder"
        }
    }

    private static func formatStem(baseName: String, number: Int, padWidth: Int, separator: String) -> String {
        let digits = String(number)
        let padded = digits.count < padWidth ? String(repeating: "0", count: padWidth - digits.count) + digits : digits
        let trimmed = baseName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? padded : "\(trimmed)\(separator)\(padded)"
    }
}

extension ItemStorage {
    /// Applies a validated list of `(url, proposedName)` renames to Holdall-owned files.
    ///
    /// When files in the same folder swap or chain names (e.g. `a.txt → b.txt`, `b.txt → a.txt`),
    /// colliding items pass through temporary names first so no move fails with `.nameTaken`.
    public func batchRename(_ pairs: [(url: URL, proposedName: String)]) -> [Result<URL, any Error>] {
        struct Planned {
            let index: Int
            let source: URL
            let proposedName: String
            let destination: URL
            let folderKey: String
            let sourceLower: String
            let destLower: String
        }

        var results: [Result<URL, any Error>?] = Array(repeating: nil, count: pairs.count)
        var planned: [Planned] = []
        planned.reserveCapacity(pairs.count)

        for (index, pair) in pairs.enumerated() {
            guard owns(pair.url) else {
                results[index] = .failure(FileRename.Failure.notOwned)
                continue
            }
            let resolved: String
            do {
                resolved = try FileRename.resolvedName(
                    proposed: pair.proposedName, original: pair.url.lastPathComponent)
            } catch {
                results[index] = .failure(error)
                continue
            }
            if resolved == pair.url.lastPathComponent {
                results[index] = .success(pair.url)
                continue
            }
            let folder = pair.url.deletingLastPathComponent()
            let destination = folder.appendingPathComponent(resolved, isDirectory: false)
            planned.append(
                Planned(
                    index: index,
                    source: pair.url,
                    proposedName: resolved,
                    destination: destination,
                    folderKey: folder.standardizedFileURL.path,
                    sourceLower: pair.url.lastPathComponent.lowercased(),
                    destLower: resolved.lowercased()))
        }

        // Group by folder so same-folder swaps/chains are detected cleanly.
        let byFolder = Dictionary(grouping: planned, by: \.folderKey)
        let fileManager = FileManager.default

        for group in byFolder.values {
            let sourceNames = Set(group.map(\.sourceLower))
            let hasOverlap = group.contains { item in
                sourceNames.contains(item.destLower) && item.destLower != item.sourceLower
            }

            if !hasOverlap {
                for item in group {
                    do {
                        results[item.index] = .success(try rename(item.source, to: item.proposedName))
                    } catch {
                        results[item.index] = .failure(error)
                    }
                }
                continue
            }

            // Two-phase move for same-folder swaps/chains:
            // 1. Pre-validate the entire group iteratively before moving anything on disk.
            //    If any item fails (duplicate target or unrelated file occupying its destination),
            //    its source stays occupied, which can in turn block an upstream item in a chain.
            var active = group
            while true {
                var removedAny = false
                let targetCounts = Dictionary(grouping: active, by: \.destLower).mapValues(\.count)
                let activeSources = Set(active.map(\.sourceLower))
                var next: [Planned] = []
                next.reserveCapacity(active.count)
                for item in active {
                    if (targetCounts[item.destLower] ?? 0) > 1 {
                        results[item.index] = .failure(FileRename.Failure.nameTaken)
                        removedAny = true
                        continue
                    }
                    let isBatchSource = activeSources.contains(item.destLower)
                    if !isBatchSource, fileManager.fileExists(atPath: item.destination.path) {
                        results[item.index] = .failure(FileRename.Failure.nameTaken)
                        removedAny = true
                        continue
                    }
                    next.append(item)
                }
                active = next
                if !removedAny { break }
            }
            guard !active.isEmpty else { continue }

            // 2. Phase 1: stage every active item in the group to a unique temporary file.
            //    If any staging move fails, roll back everything already staged so no file is lost.
            var staged: [(item: Planned, temp: URL)] = []
            var phase1Error: (index: Int, error: any Error)?
            for item in active {
                let temp = item.source.deletingLastPathComponent()
                    .appendingPathComponent(".batch-rename-\(UUID().uuidString)", isDirectory: false)
                do {
                    try fileManager.moveItem(at: item.source, to: temp)
                    staged.append((item, temp))
                } catch {
                    phase1Error = (item.index, error)
                    break
                }
            }
            if let failure = phase1Error {
                for entry in staged {
                    try? fileManager.moveItem(at: entry.temp, to: entry.item.source)
                }
                for item in active {
                    if item.index == failure.index {
                        results[item.index] = .failure(failure.error)
                    } else {
                        results[item.index] = .failure(FileRename.Failure.nameTaken)
                    }
                }
                continue
            }

            // 3. Phase 2: move staged temps to their final destinations.
            //    If any move fails, re-stage already-committed entries back to their temps and
            //    restore every item in the group to its original source so nothing is stranded.
            var committed: [(item: Planned, temp: URL)] = []
            var phase2Error: (index: Int, error: any Error)?
            for entry in staged {
                do {
                    try fileManager.moveItem(at: entry.temp, to: entry.item.destination)
                    committed.append(entry)
                } catch {
                    phase2Error = (entry.item.index, error)
                    break
                }
            }
            if let failure = phase2Error {
                for entry in committed {
                    try? fileManager.moveItem(at: entry.item.destination, to: entry.temp)
                }
                for entry in staged {
                    try? fileManager.moveItem(at: entry.temp, to: entry.item.source)
                }
                for entry in staged {
                    if entry.item.index == failure.index {
                        results[entry.item.index] = .failure(failure.error)
                    } else {
                        results[entry.item.index] = .failure(FileRename.Failure.nameTaken)
                    }
                }
            } else {
                for entry in committed {
                    results[entry.item.index] = .success(entry.item.destination)
                }
            }
        }

        return results.map { $0 ?? .failure(FileRename.Failure.invalidCharacter) }
    }
}
