import Foundation
import Testing

@testable import ShelfCore

@Suite("BookmarkPolicy")
struct BookmarkPolicyTests {
    private struct Refused: Error {}
    private let file = URL(fileURLWithPath: "/tmp/file.txt")

    @Test func aFileThatCanOnlyBeReadIsBookmarkedForReading() {
        var asked: [URL.BookmarkCreationOptions] = []
        let made = BookmarkPolicy.securityScoped.bookmark(for: file) { _, options in
            asked.append(options)
            if !options.contains(.securityScopeAllowOnlyReadAccess) { throw Refused() }
            return Data([1])
        }
        #expect(made == Data([1]))
        #expect(asked == [[.withSecurityScope], [.withSecurityScope, .securityScopeAllowOnlyReadAccess]])
    }

    @Test func aFileThatCanBeWrittenIsAskedForOnce() {
        var asked = 0
        let made = BookmarkPolicy.securityScoped.bookmark(for: file) { _, _ in
            asked += 1
            return Data([2])
        }
        #expect(made == Data([2]))
        #expect(asked == 1)
    }

    @Test func aFileOutOfReachHasNoBookmark() {
        var asked = 0
        let made = BookmarkPolicy.securityScoped.bookmark(for: file) { _, _ in
            asked += 1
            throw Refused()
        }
        #expect(made == nil)
        #expect(asked == 2)
    }

    @Test func plainBookmarksHaveNoSecondWay() {
        var asked = 0
        let made = BookmarkPolicy.plain.bookmark(for: file) { _, _ in
            asked += 1
            throw Refused()
        }
        #expect(made == nil)
        #expect(asked == 1)
    }

    @Test func aRealFileIsBookmarked() throws {
        let scratch = try TemporaryDirectory()
        let url = scratch.url.appendingPathComponent("real.txt")
        try Data("x".utf8).write(to: url)
        #expect(BookmarkPolicy.plain.bookmark(for: url) != nil)
    }
}
