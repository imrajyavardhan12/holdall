import Foundation
import Testing

@testable import ShelfCore

@Suite("CloseQuestion")
struct CloseQuestionTests {
    private let away = ShelfItem(url: URL(fileURLWithPath: "/Volumes/Gone/a.txt"), origin: .userFile)
    private let own = ShelfItem(url: URL(fileURLWithPath: "/storage/1/Picture.png"), origin: .materialized)
    private let ownGone = ShelfItem(url: URL(fileURLWithPath: "/storage/2/Picture.png"), origin: .materialized)

    private func question(_ unsaved: [[ShelfItem]]) -> CloseQuestion {
        CloseQuestion(unsaved: unsaved) { $0 == own.url || $0 == away.url }
    }

    @Test func aFileOutOfReachIsForgotten() {
        let question = question([[away]])
        #expect(question.onlyCopyCount == 0)
        #expect(question.message == "Holdall can’t save 1 item.")
        #expect(
            question.explanation
                == "Its file can’t be reached. If you close the shelf anyway, Holdall forgets it and keeps everything else."
        )
    }

    @Test func theQuestionSaysWhenTheOnlyCopyWouldBeDeleted() {
        #expect(question([[own]]).explanation.contains("the only copy, which will be deleted"))
        #expect(!question([[own]]).explanation.contains("can’t be reached"))
        #expect(question([[away, own]]).explanation.contains("only copy of 1 of them"))
        // Nothing is left of it to delete.
        #expect(question([[ownGone]]).onlyCopyCount == 0)
    }

    @Test func oneQuestionCoversEveryShelf() {
        let question = question([[away, own], [ownGone]])
        #expect(question.itemCount == 3)
        #expect(question.shelfCount == 2)
        #expect(question.message == "Holdall can’t save 3 items.")
        #expect(question.explanation.contains("close the shelves anyway"))
    }

    @Test func onlyWhatStillCantBeSavedIsLetGo() throws {
        let scratch = try TemporaryDirectory()
        let ready = ShelfItem(url: try scratch.makeFile(named: "ready.txt"), origin: .userFile)
        let known = ArchivedShelf.Item.bookmarks(for: [ready], policy: .plain)
        let kept = CloseQuestion.kept(of: [away, ready, own], lettingGoOf: [away.id, ready.id], known: known)
        #expect(kept == [ready, own])
    }
}
