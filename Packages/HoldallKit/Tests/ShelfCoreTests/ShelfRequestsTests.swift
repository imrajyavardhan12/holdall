import Testing

@testable import ShelfCore

@Suite("Deferred shelf requests")
struct ShelfRequestsTests {
    @Test(arguments: [ShelfRequests.Wait.action, .bookmarks, .answer(without: [])])
    func showingCancelsTheCloseButNotAPendingPin(_ wait: ShelfRequests.Wait) {
        var requests = ShelfRequests()
        requests.pinAfterBookmarks = true
        requests.closeAfter = wait
        requests.show()
        #expect(requests.closeAfter == nil)
        #expect(requests.pinAfterBookmarks)
    }
}
