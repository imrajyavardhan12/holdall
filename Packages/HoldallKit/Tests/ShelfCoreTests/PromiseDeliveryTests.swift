import Foundation
import Testing

@testable import ShelfCore

@Suite("PromiseDelivery")
struct PromiseDeliveryTests {
    let first = URL(fileURLWithPath: "/tmp/promise/first.txt")
    let second = URL(fileURLWithPath: "/tmp/promise/second.txt")

    @Test func oneFileSettlesThePromise() {
        var delivery = PromiseDelivery(expectedFiles: 1, hasFallback: false)
        #expect(delivery.fileArrived(first) == .deliver(first, settles: true))
        #expect(delivery.timedOut() == .none)
    }

    @Test func everyFileOfOnePromiseIsKept() {
        // One promise can deliver several files into one folder. The second is not a late duplicate: deleting it
        // (or worse, its folder, with the first in it) would lose what is already on the shelf.
        var delivery = PromiseDelivery(expectedFiles: 2, hasFallback: false)
        #expect(delivery.fileArrived(first) == .deliver(first, settles: true))
        #expect(delivery.fileArrived(second) == .deliver(second, settles: false))
    }

    @Test func moreFilesThanNamedAreKeptToo() {
        // How many files a promise holds isn't always known up front.
        var delivery = PromiseDelivery(expectedFiles: nil, hasFallback: true)
        #expect(delivery.fileArrived(first) == .deliver(first, settles: true))
        #expect(delivery.fileArrived(second) == .deliver(second, settles: false))
    }

    @Test func aFailureSettlesOnlyOnceEveryFileHasFailed() {
        var delivery = PromiseDelivery(expectedFiles: 2, hasFallback: true)
        #expect(delivery.fileFailed() == .none)
        #expect(delivery.fileArrived(second) == .deliver(second, settles: true))

        var failing = PromiseDelivery(expectedFiles: 2, hasFallback: true)
        #expect(failing.fileFailed() == .none)
        #expect(failing.fileFailed() == .useFallback)
    }

    @Test func withoutAKnownCountTheFirstFailureSettles() {
        var delivery = PromiseDelivery(expectedFiles: nil, hasFallback: true)
        #expect(delivery.fileFailed() == .useFallback)
        var bare = PromiseDelivery(expectedFiles: nil, hasFallback: false)
        #expect(bare.fileFailed() == .settleEmpty)
    }

    @Test func aFileAfterTheFallbackIsDiscardedAlone() {
        // The fallback picture stands in for it already; only that file goes, never the folder.
        var delivery = PromiseDelivery(expectedFiles: 1, hasFallback: true)
        #expect(delivery.timedOut() == .useFallback)
        #expect(delivery.fileArrived(first) == .discard(first))
    }

    @Test func filesAfterTheFallbackAreKeptWhenThePromiseNamesSeveral() {
        // One picture stands in for one file at most: when the promise names more, losing them would lose what nothing
        // on the shelf replaced. A duplicate is the lesser harm.
        var delivery = PromiseDelivery(expectedFiles: 2, hasFallback: true)
        #expect(delivery.timedOut() == .useFallback)
        #expect(delivery.fileArrived(first) == .deliver(first, settles: false))
        #expect(delivery.fileArrived(second) == .deliver(second, settles: false))
    }

    @Test func theFallbackStandsInForOneFileOnly() {
        // The named count isn't reliable: a promise naming one file may bring two. The picture replaced the first.
        var delivery = PromiseDelivery(expectedFiles: 1, hasFallback: true)
        #expect(delivery.timedOut() == .useFallback)
        #expect(delivery.fileArrived(first) == .discard(first))
        #expect(delivery.fileArrived(second) == .deliver(second, settles: false))
    }

    @Test func moreFilesThanNamedArriveStillDelivered() {
        // The named count isn't reliable for legacy promises: a file past it is still delivered.
        var delivery = PromiseDelivery(expectedFiles: 1, hasFallback: false)
        #expect(delivery.fileArrived(first) == .deliver(first, settles: true))
        #expect(delivery.fileArrived(second) == .deliver(second, settles: false))
    }

    @Test func aFileAfterATimeoutWithNothingToShowIsKept() {
        // No fallback stood in for it: arriving late, it is still what the user dropped.
        var delivery = PromiseDelivery(expectedFiles: 1, hasFallback: false)
        #expect(delivery.timedOut() == .settleEmpty)
        #expect(delivery.fileArrived(first) == .deliver(first, settles: false))
    }

    @Test func settlingHappensOnce() {
        var delivery = PromiseDelivery(expectedFiles: 2, hasFallback: true)
        #expect(delivery.fileArrived(first) == .deliver(first, settles: true))
        #expect(delivery.timedOut() == .none)
        #expect(delivery.fileFailed() == .none)
        #expect(delivery.fileArrived(second) == .deliver(second, settles: false))
    }

    @Test func aFallbackIsUsedOnlyOnce() {
        var delivery = PromiseDelivery(expectedFiles: nil, hasFallback: true)
        #expect(delivery.fileFailed() == .useFallback)
        #expect(delivery.timedOut() == .none)
        #expect(delivery.fileFailed() == .none)
    }
}
