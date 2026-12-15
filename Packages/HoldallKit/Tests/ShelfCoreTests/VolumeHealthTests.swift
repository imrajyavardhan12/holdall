import Foundation
import Testing

@testable import ShelfCore

@Suite("VolumeKey")
struct VolumeKeyTests {
    private func key(_ path: String) -> String { VolumeKey.of(URL(fileURLWithPath: path)) }

    @Test func aMountedVolumeIsItsOwn() {
        #expect(key("/Volumes/Share/Projects/a.txt") == "/Volumes/Share")
        #expect(key("/Volumes/Share") == "/Volumes/Share")
        #expect(key("/Volumes/Other/a.txt") != key("/Volumes/Share/a.txt"))
    }

    @Test func theStartupDiskIsOneVolumeHoweverItIsReached() {
        #expect(key("/Users/someone/Desktop/a.txt") == "/")
        #expect(key("/System/Volumes/Data/Users/someone/a.txt") == "/")
        #expect(key("/private/tmp/a.txt") == "/")
        #expect(key("/") == "/")
        #expect(key("/Volumes") == "/")
    }

    @Test func networkMountsAreKeyedByServer() {
        #expect(key("/Network/Servers/nas/home/a.txt") == "/Network/Servers/nas")
        #expect(key("/net/nas/share/a.txt") == "/net/nas")
        #expect(key("/net/nas/a.txt") != key("/net/other/a.txt"))
    }

    @Test func aVolumeMountedElsewhereIsItsOwn() {
        let mounts = ["/Users/someone/mnt", "/Users/someone/mnt/inner"]
        func key(_ path: String) -> String { VolumeKey.of(URL(fileURLWithPath: path), mounts: mounts) }
        #expect(key("/Users/someone/mnt/a.txt") == "/Users/someone/mnt")
        #expect(key("/Users/someone/mnt") == "/Users/someone/mnt")
        #expect(key("/Users/someone/mnt/inner/a.txt") == "/Users/someone/mnt/inner")
        #expect(key("/Users/someone/mnt-notes/a.txt") == VolumeKey.startup)
        #expect(key("/Users/someone/a.txt") == VolumeKey.startup)
    }

    @Test func cloudStorageProvidersAreTheirOwn() {
        // A file provider that stops answering blocks reads of its folder like a server would.
        let drive = key("/Users/someone/Library/CloudStorage/GoogleDrive-x/My Drive/a.txt")
        #expect(drive == "/Users/someone/Library/CloudStorage/GoogleDrive-x")
        #expect(key("/Users/someone/Library/CloudStorage/Dropbox/a.txt") != drive)
        #expect(
            key("/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/a.txt")
                == "/Users/someone/Library/Mobile Documents")
        #expect(key("/Users/someone/Library/CloudStorage") == "/")
    }
}

@Suite("VolumeHealth")
struct VolumeHealthTests {
    private let start = ContinuousClock.now
    private let volume = "/Volumes/Share"

    @Test func oneCallAtATimeWhileAVolumeAnswers() {
        var health = VolumeHealth()
        #expect(health.turn(of: volume, at: start) == .start)
        health.started(volume)
        #expect(health.turn(of: volume, at: start) == .wait)
        // Other volumes don't wait for it.
        #expect(health.turn(of: "/", at: start) == .start)
        health.answered(volume)
        #expect(health.turn(of: volume, at: start) == .start)
    }

    @Test func aTimeoutHoldsReadsBackAndRetriesLaterAndLater() {
        var health = VolumeHealth()
        health.started(volume)
        health.timedOut(volume, at: start)
        let first = start + VolumeHealth.firstRetry
        #expect(health.turn(of: volume, at: start) == .retry(at: first))
        #expect(health.isUnresponsive(volume))
        // Once it's time, one call tries again beside the one still stuck.
        #expect(health.turn(of: volume, at: first) == .start)
        health.started(volume)
        #expect(health.turn(of: volume, at: first) == .wait)
        // It doesn't answer either: the wait doubles.
        health.timedOut(volume, at: first)
        #expect(health.turn(of: volume, at: first) == .retry(at: first + VolumeHealth.firstRetry * 2))
    }

    @Test func noMoreThanTwoCallsAreEverStuckOnOneVolume() {
        var health = VolumeHealth()
        health.started(volume)
        health.timedOut(volume, at: start)
        let retry = start + VolumeHealth.firstRetry
        health.started(volume)
        health.timedOut(volume, at: retry)
        // Both still stuck: however long it has been, nothing else starts until one comes back.
        #expect(health.turn(of: volume, at: retry + .seconds(3600)) == .wait)
        health.returnedLate(volume, at: retry + .seconds(3600), answering: false)
        #expect(health.turn(of: volume, at: retry + .seconds(3600)) == .start)
    }

    @Test func theWaitStopsGrowing() {
        var health = VolumeHealth()
        var now = start
        var waits: [Duration] = []
        for _ in 0..<20 {
            health.started(volume)
            health.failed(volume, at: now)
            guard case .retry(let at) = health.turn(of: volume, at: now) else {
                Issue.record("Expected a retry")
                return
            }
            waits.append(now.duration(to: at))
            now = at
        }
        #expect(waits.first == VolumeHealth.firstRetry)
        #expect(waits.allSatisfy { $0 <= VolumeHealth.longestRetry })
        #expect(waits.last == VolumeHealth.longestRetry)
    }

    @Test func aStuckCallThatComesBackWithAnAnswerMeansTheVolumeIsBack() {
        var health = VolumeHealth()
        health.started(volume)
        health.timedOut(volume, at: start)
        health.returnedLate(volume, at: start + .milliseconds(500), answering: true)
        #expect(!health.isUnresponsive(volume))
        #expect(health.turn(of: volume, at: start + .milliseconds(500)) == .start)
        // Answering resets the delay.
        health.started(volume)
        health.timedOut(volume, at: start + .seconds(1))
        #expect(
            health.turn(of: volume, at: start + .seconds(1))
                == .retry(at: start + .seconds(1) + VolumeHealth.firstRetry))
    }

    @Test func aVolumeThatAnswersAgainGoesOnBesideACallStillStuck() {
        // The retry answered: the server is back, though the first call is still blocked in the system.
        var health = VolumeHealth()
        health.started(volume)
        health.timedOut(volume, at: start)
        let retry = start + VolumeHealth.firstRetry
        health.started(volume)
        health.answered(volume)
        #expect(!health.isUnresponsive(volume))
        #expect(health.turn(of: volume, at: retry) == .start)
        // Still never more than two out at once.
        health.started(volume)
        #expect(health.turn(of: volume, at: retry) == .wait)
        health.timedOut(volume, at: retry)
        #expect(health.turn(of: volume, at: retry + .seconds(3600)) == .wait)
        health.returnedLate(volume, at: retry + .seconds(3600), answering: false)
        #expect(health.turn(of: volume, at: retry + .seconds(3600)) == .start)
    }

    @Test func aStuckCallThatComesBackWithoutAnAnswerKeepsTheWait() {
        var health = VolumeHealth()
        health.started(volume)
        health.timedOut(volume, at: start)
        health.returnedLate(volume, at: start + .milliseconds(500), answering: false)
        #expect(health.isUnresponsive(volume))
        #expect(health.turn(of: volume, at: start + .milliseconds(500)) == .retry(at: start + VolumeHealth.firstRetry))
    }

    @Test func aReadThatSaysTheVolumeIsGoneCountsAsATimeout() {
        var health = VolumeHealth()
        health.started(volume)
        health.failed(volume, at: start)
        #expect(health.turn(of: volume, at: start) == .retry(at: start + VolumeHealth.firstRetry))
        // It returned: nothing is stuck.
        #expect(health.turn(of: volume, at: start + VolumeHealth.firstRetry) == .start)
    }

    @Test func givingUpProbesImmediatelyWithoutResettingBackoff() {
        var health = VolumeHealth()
        // Fail twice so nextDelay backs off (firstRetry -> 2x -> 4x).
        health.started(volume)
        health.failed(volume, at: start)
        let first = start + VolumeHealth.firstRetry
        health.started(volume)
        health.failed(volume, at: first)
        let second = first + VolumeHealth.firstRetry * 2
        // Third attempt gives up on one file: lets the next file probe immediately, keeping the 4x backoff intact.
        health.started(volume)
        health.gaveUp(volume)
        #expect(!health.isUnresponsive(volume))
        #expect(health.turn(of: volume, at: second) == .start)
        // If the next file also fails, backoff continues from 4x instead of resetting to 1x.
        health.started(volume)
        health.failed(volume, at: second)
        #expect(health.turn(of: volume, at: second) == .retry(at: second + VolumeHealth.firstRetry * 4))

        // A late give-up while a newer batch is still stuck preserves the newer batch's backoff window.
        var late = VolumeHealth()
        late.started(volume)
        late.timedOut(volume, at: start)
        let retry1 = start + VolumeHealth.firstRetry
        late.started(volume)
        late.timedOut(volume, at: retry1)
        let retry2 = retry1 + VolumeHealth.firstRetry * 2
        late.gaveUp(volume, late: true)
        #expect(late.isUnresponsive(volume))
        #expect(late.turn(of: volume, at: retry1 + .milliseconds(100)) == .retry(at: retry2))
    }

    @Test func forgetsVolumesThatAnswerAndHaveNothingRunning() {
        var health = VolumeHealth()
        for index in 0..<100 {
            health.started("/Volumes/\(index)")
            health.answered("/Volumes/\(index)")
        }
        #expect(health.trackedCount == 0)
    }
}
