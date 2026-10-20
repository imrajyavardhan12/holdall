import Foundation
import Testing

@testable import ShelfCore

@Suite("FolderNavigation")
struct FolderNavigationTests {
    let photos = URL(fileURLWithPath: "/x/Photos", isDirectory: true)
    let trip = URL(fileURLWithPath: "/x/Photos/Trip", isDirectory: true)
    let notes = URL(fileURLWithPath: "/x/Notes.txt")

    /// `#require` can't wrap a mutating call.
    private func start(_ navigation: inout FolderNavigation, showingLoading: Bool) throws -> FolderNavigation.Listing {
        let listing = navigation.startListing(showingLoading: showingLoading)
        return try #require(listing)
    }

    @Test func startsAtTheShelfsTopLevel() {
        var navigation = FolderNavigation()
        #expect(navigation.isAtTop)
        #expect(navigation.current == nil)
        #expect(!navigation.isLoading)
        let listing = navigation.startListing(showingLoading: true)
        #expect(listing == nil)
        #expect(!navigation.isLoading)
    }

    @Test func anOpenedFolderLoadsUntilItsListingArrives() throws {
        var navigation = FolderNavigation()
        navigation.enter(photos)
        let listing = try start(&navigation, showingLoading: true)
        #expect(listing.folder == photos)
        #expect(navigation.current == photos)
        #expect(navigation.isLoading)

        let shown = navigation.finishListing(listing)
        #expect(shown)
        #expect(!navigation.isLoading)
    }

    @Test func goingBackToTheTopWhileListingStopsLoading() throws {
        var navigation = FolderNavigation()
        navigation.enter(photos)
        let listing = try start(&navigation, showingLoading: true)
        let left = navigation.goBack()
        #expect(left == photos)
        #expect(navigation.isAtTop)
        #expect(!navigation.isLoading)

        // The listing that was running arrives late: it is no longer wanted.
        let shown = navigation.finishListing(listing)
        #expect(!shown)
        #expect(!navigation.isLoading)
    }

    @Test func goingBackToAFolderShowsOnlyItsNewListing() throws {
        var navigation = FolderNavigation()
        navigation.enter(photos)
        let first = try start(&navigation, showingLoading: true)
        _ = navigation.finishListing(first)
        navigation.enter(trip)
        let tripListing = try start(&navigation, showingLoading: true)

        let left = navigation.goBack()
        #expect(left == trip)
        #expect(navigation.current == photos)
        #expect(!navigation.isLoading)
        let again = try start(&navigation, showingLoading: true)
        #expect(navigation.isLoading)

        let staleTrip = navigation.finishListing(tripListing)
        #expect(!staleTrip)
        // An older listing of the same folder is stale too.
        let stalePhotos = navigation.finishListing(first)
        #expect(!stalePhotos)
        #expect(navigation.isLoading)
        let shown = navigation.finishListing(again)
        #expect(shown)
        #expect(!navigation.isLoading)
    }

    @Test func reopeningAFolderIgnoresTheEarlierVisitsListing() throws {
        var navigation = FolderNavigation()
        navigation.enter(photos)
        let earlier = try start(&navigation, showingLoading: true)
        _ = navigation.goBack()
        navigation.enter(photos)
        let later = try start(&navigation, showingLoading: true)

        let staleShown = navigation.finishListing(earlier)
        #expect(!staleShown)
        #expect(navigation.isLoading)
        let shown = navigation.finishListing(later)
        #expect(shown)
    }

    @Test func reloadingInPlaceWhileLoadingKeepsLoadingUntilTheReloadArrives() throws {
        var navigation = FolderNavigation()
        navigation.enter(photos)
        let first = try start(&navigation, showingLoading: true)
        // Items dragged out before the first listing arrived: listed again, without clearing.
        let reload = try start(&navigation, showingLoading: false)
        #expect(navigation.isLoading)

        let staleShown = navigation.finishListing(first)
        #expect(!staleShown)
        #expect(navigation.isLoading)
        let shown = navigation.finishListing(reload)
        #expect(shown)
        #expect(!navigation.isLoading)
    }

    @Test func reloadingAShownFolderDoesNotShowLoading() throws {
        var navigation = FolderNavigation()
        navigation.enter(photos)
        _ = navigation.finishListing(try start(&navigation, showingLoading: true))
        let reload = try start(&navigation, showingLoading: false)
        #expect(!navigation.isLoading)
        let shown = navigation.finishListing(reload)
        #expect(shown)
    }

    @Test func enteringAFolderBeforeItsParentIsListedIgnoresTheParentsListing() throws {
        var navigation = FolderNavigation()
        navigation.enter(photos)
        let parent = try start(&navigation, showingLoading: true)
        navigation.enter(trip)
        #expect(!navigation.isLoading)
        let child = try start(&navigation, showingLoading: true)

        let parentShown = navigation.finishListing(parent)
        #expect(!parentShown)
        #expect(navigation.isLoading)
        let shown = navigation.finishListing(child)
        #expect(shown)
        #expect(!navigation.isLoading)
    }

    @Test func goingBackAtTheTopDoesNothing() {
        var navigation = FolderNavigation()
        let left = navigation.goBack()
        #expect(left == nil)
        #expect(navigation.isAtTop)
    }

    @Test func removingTheOpenedItemFromTheShelfReturnsToTheTopWhileListing() throws {
        var navigation = FolderNavigation()
        navigation.enter(photos)
        navigation.enter(trip)
        let listing = try start(&navigation, showingLoading: true)

        // Still on the shelf, spelled differently: the folders stay open.
        let respelled = URL(fileURLWithPath: "/x/./Photos", isDirectory: true)
        let keptLeft = navigation.shelfChanged(holding: [notes, respelled])
        #expect(!keptLeft)
        #expect(navigation.current == trip)
        #expect(navigation.isLoading)

        let removedLeft = navigation.shelfChanged(holding: [notes])
        #expect(removedLeft)
        #expect(navigation.isAtTop)
        #expect(!navigation.isLoading)
        let shown = navigation.finishListing(listing)
        #expect(!shown)
    }

    @Test func atTheTopTheShelfChangingLeavesNothing() {
        var navigation = FolderNavigation()
        let left = navigation.shelfChanged(holding: [])
        #expect(!left)
    }

    @Test func returningToTheTopEndsLoading() throws {
        var navigation = FolderNavigation()
        navigation.enter(photos)
        let listing = try start(&navigation, showingLoading: true)
        navigation.returnToTop()
        #expect(navigation.isAtTop)
        #expect(!navigation.isLoading)
        let shown = navigation.finishListing(listing)
        #expect(!shown)
    }
}
