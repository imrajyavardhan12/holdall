import Foundation
import Testing
import os

@testable import ShelfCore

@Suite("FolderContents")
struct FolderContentsTests {
    let scratch: TemporaryDirectory

    init() throws {
        scratch = try TemporaryDirectory()
    }

    @Test func childrenAreSortedLikeFinderAndHiddenOnesSkipped() throws {
        for name in ["File 10.txt", "file 2.txt", ".DS_Store", "Alpha.txt"] {
            _ = try scratch.makeFile(named: name)
        }
        try FileManager.default.createDirectory(
            at: scratch.url.appendingPathComponent("Beta"), withIntermediateDirectories: false)

        let names = try FolderContents.children(of: scratch.url).map(\.lastPathComponent)
        #expect(names == ["Alpha.txt", "Beta", "file 2.txt", "File 10.txt"])
    }

    @Test func fileSizeIsItsLength() throws {
        let file = try scratch.makeFile(named: "a.txt", contents: String(repeating: "x", count: 1234))
        #expect(try FolderContents.totalSize(of: file, cancellation: .never) == 1234)
    }

    @Test func folderSizeSumsNestedFilesIncludingHiddenOnes() throws {
        let nested = scratch.url.appendingPathComponent("Nested/Deeper", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        _ = try scratch.makeFile(named: "a.txt", contents: String(repeating: "x", count: 100))
        _ = try scratch.makeFile(named: ".hidden", contents: String(repeating: "x", count: 10))
        try Data(count: 1000).write(to: nested.appendingPathComponent("b.bin"))

        #expect(try FolderContents.totalSize(of: scratch.url, cancellation: .never) == 1110)
    }

    @Test func symbolicLinksAreNotFollowed() throws {
        let outside = try TemporaryDirectory()
        try Data(count: 5000).write(to: outside.url.appendingPathComponent("big.bin"))
        _ = try scratch.makeFile(named: "a.txt", contents: "abc")
        try FileManager.default.createSymbolicLink(
            at: scratch.url.appendingPathComponent("link"), withDestinationURL: outside.url)

        #expect(try FolderContents.totalSize(of: scratch.url, cancellation: .never) == 3)
    }

    @Test func emptyFolderHasZeroSize() throws {
        #expect(try FolderContents.totalSize(of: scratch.url, cancellation: .never) == 0)
    }

    @Test func aCancelledSizeStopsPartway() throws {
        for name in ["a.txt", "b.txt", "c.txt", "d.txt"] {
            _ = try scratch.makeFile(named: name)
        }
        // Cancelled once the scan has looked at two entries.
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let cancellation = Cancellation {
            checks.withLock {
                $0 += 1
                return $0 > 2
            }
        }
        #expect(throws: CancellationError.self) {
            try FolderContents.totalSize(of: scratch.url, cancellation: cancellation)
        }
        #expect(checks.withLock { $0 } == 3)
    }
}
