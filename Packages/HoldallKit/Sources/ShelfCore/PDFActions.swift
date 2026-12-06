import Foundation
import PDFKit

/// PDF transforms using Apple's `PDFKit`. Non-destructive: writes new files into Holdall storage and never alters user
/// originals. Blocking: run off the main thread.
public enum PDFActions {
    public enum Failure: Error, Equatable {
        case nothingToMerge
        case unreadablePDF
        case lockedPDF
        case emptyPassword
        case unsupportedPassword
        case writeFailed
    }

    /// Merges `urls` in order into a single PDF at `destination`, returning the total number of pages written.
    /// Checks `cancellation` between documents and pages. Refuses password-protected PDFs instead of writing blank pages.
    @discardableResult
    public static func merge(_ urls: [URL], to destination: URL, cancellation: Cancellation = .never) throws -> Int {
        guard urls.count >= 2 else { throw Failure.nothingToMerge }
        let merged = PDFDocument()
        for url in urls {
            try cancellation.checkCancellation()
            guard let source = PDFDocument(url: url) else {
                throw Failure.unreadablePDF
            }
            guard !source.isLocked else {
                throw Failure.lockedPDF
            }
            guard source.pageCount > 0 else {
                throw Failure.unreadablePDF
            }
            for pageIndex in 0..<source.pageCount {
                try cancellation.checkCancellation()
                guard let page = source.page(at: pageIndex) else { continue }
                merged.insert(page, at: merged.pageCount)
            }
        }
        try cancellation.checkCancellation()
        guard merged.pageCount > 0, merged.write(to: destination) else {
            try? FileManager.default.removeItem(at: destination)
            throw Failure.writeFailed
        }
        return merged.pageCount
    }

    /// PDFKit's standard encryption accepts printable ASCII characters (`0x20...0x7E`).
    public static func isSupportedPassword(_ password: String) -> Bool {
        !password.isEmpty && password.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value <= 0x7E }
    }

    /// Writes a password-protected copy of `url` into `directory` without modifying the original.
    /// Refuses empty or non-ASCII passwords and PDFs that are already locked.
    public static func protect(_ url: URL, password: String, into directory: URL) throws -> URL {
        guard !password.isEmpty else { throw Failure.emptyPassword }
        guard isSupportedPassword(password) else { throw Failure.unsupportedPassword }
        guard let source = PDFDocument(url: url) else { throw Failure.unreadablePDF }
        guard !source.isLocked else { throw Failure.lockedPDF }
        guard source.pageCount > 0 else { throw Failure.unreadablePDF }
        let base = url.deletingPathExtension().lastPathComponent
        let name = base.isEmpty ? "Document" : base
        let destination = directory.appendingPathComponent("\(name) (Protected).pdf")
        let options: [PDFDocumentWriteOption: Any] = [
            .userPasswordOption: password,
            .ownerPasswordOption: password,
        ]
        guard source.write(to: destination, withOptions: options) else {
            try? FileManager.default.removeItem(at: destination)
            throw Failure.writeFailed
        }
        return destination
    }
}
