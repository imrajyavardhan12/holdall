import Foundation

/// What to do with each thing a file promise reports: a file, a failure, its deadline. One promise can deliver
/// several files into one folder, so a second file is not a late duplicate. Pure: the caller receives the files and
/// keeps the clock.
public struct PromiseDelivery: Sendable {
    public enum Action: Equatable, Sendable {
        /// Put the file on the shelf. `settles`: the first answer the promise gives, which ends its wait.
        case deliver(URL, settles: Bool)
        /// Settle with the drag's inline picture instead (it stands in for the promised files).
        case useFallback
        /// Settle with nothing.
        case settleEmpty
        /// Delete this file alone: the first to arrive after the fallback stood in for it (the promise named one file
        /// at most).
        case discard(URL)
        case none
    }

    private enum Settlement {
        case delivered, fallback, empty
    }

    /// How many files the promise names, when it says (`NSFilePromiseReceiver.fileNames`).
    private let expectedFiles: Int?
    private let hasFallback: Bool
    private var settlement: Settlement?
    /// Files and failures reported so far.
    private var answers = 0
    /// Whether the file the fallback stood in for has arrived (and was discarded).
    private var replacedFileArrived = false

    public init(expectedFiles: Int?, hasFallback: Bool) {
        self.expectedFiles = expectedFiles.flatMap { $0 > 0 ? $0 : nil }
        self.hasFallback = hasFallback
    }

    public mutating func fileArrived(_ url: URL) -> Action {
        answers += 1
        switch settlement {
        case nil:
            settlement = .delivered
            return .deliver(url, settles: true)
        case .delivered, .empty:
            // Another file of this promise, or one that came after its wait gave up with nothing to show.
            return .deliver(url, settles: false)
        case .fallback:
            // One picture stands in for one file: when the promise names more, or brings more than it named, the
            // rest are still wanted.
            if let expectedFiles, expectedFiles > 1 { return .deliver(url, settles: false) }
            guard replacedFileArrived else {
                replacedFileArrived = true
                return .discard(url)
            }
            return .deliver(url, settles: false)
        }
    }

    /// A file that couldn't be received. The wait ends with the fallback once every named file has failed, or at
    /// once when the count isn't known.
    public mutating func fileFailed() -> Action {
        answers += 1
        guard settlement == nil else { return .none }
        if let expectedFiles, answers < expectedFiles { return .none }
        return settleWithoutFiles()
    }

    public mutating func timedOut() -> Action {
        guard settlement == nil else { return .none }
        return settleWithoutFiles()
    }

    private mutating func settleWithoutFiles() -> Action {
        settlement = hasFallback ? .fallback : .empty
        return hasFallback ? .useFallback : .settleEmpty
    }
}
