import Foundation
import PDFKit

/// PDF transforms using Apple's `PDFKit`. Non-destructive: writes new files into Holdall storage and never alters user
/// originals. Blocking: run off the main thread.
public enum PDFActions {
    public enum Failure: Error, Equatable {
        case nothingToMerge
        case unreadablePDF
        case writeFailed
    }

    /// Merges `urls` in order into a single PDF at `destination`, returning the total number of pages written.
    /// Checks `cancellation` between documents and pages.
    @discardableResult
    public static func merge(_ urls: [URL], to destination: URL, cancellation: Cancellation = .never) throws -> Int {
        guard urls.count >= 2 else { throw Failure.nothingToMerge }
        let merged = PDFDocument()
        for url in urls {
            try cancellation.checkCancellation()
            guard let source = PDFDocument(url: url), source.pageCount > 0 else {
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
}
