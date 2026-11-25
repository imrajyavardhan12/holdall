import Foundation
import os

/// Makes a zip archive of items, as Finder's Compress does (ADR 0021), with `ditto`, which can be stopped part-way.
public enum Archiver {
    public enum Failure: Error, Equatable {
        case nothingToArchive
        /// `ditto` ended unsuccessfully, with this status.
        case dittoFailed(Int32)
    }

    /// The archive's name: the item's own name for one item (`Report.pdf.zip`, `Photos.zip`), `Archive.zip` for
    /// several.
    public static func archiveName(for items: [URL]) -> String {
        guard items.count == 1, let item = items.first else { return "Archive.zip" }
        let name = item.lastPathComponent
        return (name.isEmpty || name == "/" ? "Archive" : name) + ".zip"
    }

    /// Zips `items` into `archive`, which mustn't exist yet. Several items are first cloned side by side into
    /// `staging` (a folder of Holdall's own that mustn't exist yet, removed afterwards), so the archive holds them at
    /// its top, as Finder's does. Cancelling the task stops the work; then, or on failure, nothing is left at
    /// `archive` or `staging`.
    public static func archive(_ items: [URL], to archive: URL, staging: URL) async throws {
        guard let first = items.first else { throw Failure.nothingToArchive }
        guard items.count > 1 else {
            try await zip(first, to: archive, keepsParent: true)
            return
        }
        // Cloning asks the disk and may copy (from another volume): a blocking call. It is waited for to its end even
        // when stopped (it stops after the item it's on), so that nothing it wrote is left when this returns.
        let io = BlockingIO.fileSystem
        do {
            try await io.runToEnd { cancellation in try stage(items, in: staging, cancellation: cancellation) }
            try Task.checkCancellation()
            try await zip(staging, to: archive, keepsParent: false)
        } catch {
            _ = try? await io.runToEnd { _ in try FileManager.default.removeItem(at: staging) }
            throw error
        }
        _ = try? await io.runToEnd { _ in try FileManager.default.removeItem(at: staging) }
    }

    /// Clones each item into `staging` under a free name (copies, from another volume), checking `cancellation`
    /// between items. On failure `staging` is removed.
    static func stage(_ items: [URL], in staging: URL, cancellation: Cancellation = .never) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            var names: Set<String> = []
            for item in items {
                try cancellation.checkCancellation()
                // Case-insensitive, as most volumes are.
                let name = FileNaming.unoccupied(item.lastPathComponent) { names.contains($0.lowercased()) }
                names.insert(name.lowercased())
                try fileManager.copyItem(at: item, to: staging.appendingPathComponent(name))
            }
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    private static func zip(_ source: URL, to archive: URL, keepsParent: Bool) async throws {
        let run = DittoRun(
            arguments: ["-c", "-k", "--sequesterRsrc"] + (keepsParent ? ["--keepParent"] : [])
                + [source.path, archive.path])
        do {
            let status = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    run.start { continuation.resume(with: $0) }
                }
            } onCancel: {
                run.stop()
            }
            try Task.checkCancellation()
            guard status == 0 else { throw Failure.dittoFailed(status) }
        } catch {
            // Stopped part-way, `ditto` leaves what it wrote.
            try? FileManager.default.removeItem(at: archive)
            throw error
        }
    }
}

/// One run of `ditto`, which can be stopped from any thread, even before it starts.
///
/// `Process` predates `Sendable`. It is safe to share here because every use of it, and the flag saying it was
/// stopped, is behind `lock`; its termination handler is called once, on a thread of Foundation's.
private final class DittoRun: @unchecked Sendable {
    private let process = Process()
    private let lock = OSAllocatedUnfairLock(initialState: false)

    init(arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    /// Runs it, calling `finished` once with its exit status, or with `CancellationError` if it was stopped first.
    func start(finished: @escaping @Sendable (Result<Int32, Error>) -> Void) {
        let outcome: Result<Void, Error> = lock.withLock { stopped in
            guard !stopped else { return .failure(CancellationError()) }
            process.terminationHandler = { ended in finished(.success(ended.terminationStatus)) }
            let launched = Result { try process.run() }
            if case .failure = launched { process.terminationHandler = nil }
            return launched
        }
        if case .failure(let error) = outcome { finished(.failure(error)) }
    }

    func stop() {
        lock.withLock { stopped in
            stopped = true
            if process.isRunning { process.terminate() }
        }
    }
}
