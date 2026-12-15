import Testing

@testable import ShelfCore

@Suite("Pending link previews")
@MainActor
struct PendingLinkPreviewsTests {
    @Test func quittingSkipsNetworkWorkButDeliversEachLinkBeforeReportingReady() async {
        let previews = PendingLinkPreviews()
        var events: [String] = []
        previews.onDrained = { events.append("ready") }
        for _ in 0..<2 {
            previews.start {
                events.append("fetch")
                return "title"
            } deliver: { title in
                events.append(title ?? "plain")
            }
        }
        previews.skip()
        #expect(previews.isPending)
        for _ in 0..<100 where previews.isPending { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(events == ["plain", "plain", "ready"])
    }

    @Test func aPreviewAlreadyInFlightStillDeliversOnce() async {
        let previews = PendingLinkPreviews()
        var began = false
        var delivered: [String] = []
        previews.start {
            began = true
            try? await Task.sleep(for: .seconds(5))
            return "late"
        } deliver: { title in
            delivered.append(title ?? "plain")
        }
        for _ in 0..<100 where !began { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(began)
        previews.skip()
        previews.skip()
        for _ in 0..<100 where previews.isPending { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(delivered == ["plain"])
    }
}
