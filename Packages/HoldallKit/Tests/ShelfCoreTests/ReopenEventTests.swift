import Testing

@testable import ShelfCore

@Suite("ReopenEvent")
struct ReopenEventTests {
    @Test(arguments: ["com.apple.finder", "com.apple.Spotlight", "com.apple.dock", "com.raycast.macos"])
    func launchingHoldallAgainOpensAShelf(sender: String) {
        #expect(ReopenEvent.opensShelf(sentBy: sender) == true)
    }

    @Test(arguments: [
        "com.apple.WorkflowKit.BackgroundShortcutRunner", "com.apple.WorkflowKit.ShortcutsViewService",
        "com.apple.shortcuts", "com.apple.shortcuts.ShortcutsCommandLine",
    ])
    func shortcutsReachingTheAppDoesNot(sender: String) {
        // It sends one on the way to running an action, which opened a shelf beside whatever the action did.
        #expect(ReopenEvent.opensShelf(sentBy: sender) == false)
    }

    @Test func aNameThatOnlyLooksLikeShortcutsStillOpensAShelf() {
        #expect(ReopenEvent.opensShelf(sentBy: "com.apple.shortcutsomething") == true)
        #expect(ReopenEvent.opensShelf(sentBy: "com.example.shortcuts") == true)
    }

    @Test func aSenderWithNoNameIsNotDecidedAtOnce() {
        // Measured: Shortcuts' runner has no name yet in about a third of its events.
        #expect(ReopenEvent.opensShelf(sentBy: nil) == nil)
    }

    @Test func afterWaitingAnActionMeansShortcutsSentIt() {
        #expect(!ReopenEvent.opensShelf(sentBy: nil, actionFollowed: true))
    }

    @Test func afterWaitingAStillUnnamedSenderWithNoActionIsALaunch() {
        // `open` from the command line, say: someone launching Holdall again isn't ignored for want of a name.
        #expect(ReopenEvent.opensShelf(sentBy: nil, actionFollowed: false))
    }

    @Test func afterWaitingANameThatArrivedDecides() {
        #expect(
            !ReopenEvent.opensShelf(sentBy: "com.apple.WorkflowKit.BackgroundShortcutRunner", actionFollowed: false))
        #expect(ReopenEvent.opensShelf(sentBy: "com.apple.finder", actionFollowed: false))
    }
}
