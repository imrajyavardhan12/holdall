import Darwin
import Foundation
import os

/// Which volume a file is on, worked out from its path alone: asking the disk is what may not answer.
///
/// Files on one volume share its fate: when a server or a cloud provider stops answering, every read of a file there
/// blocks. A disk mounted elsewhere is found in the system's list of mounts, which doesn't ask the disk either. A path
/// through a symbolic link counts as where the link is: following it could block.
public enum VolumeKey {
    public static let startup = "/"

    public static func of(_ url: URL) -> String { of(url, mounts: Mounts.current) }

    /// - Parameter mounts: Where volumes are mounted.
    static func of(_ url: URL, mounts: @autoclosure () -> [String]) -> String {
        let parts = url.pathComponents
        func prefix(_ count: Int) -> String { "/" + parts[1..<count].joined(separator: "/") }
        if parts.count >= 3, parts[1] == "Volumes" { return prefix(3) }
        if parts.count >= 4, parts[1] == "Network", parts[2] == "Servers" { return prefix(4) }
        if parts.count >= 3, parts[1] == "net" { return prefix(3) }
        // File providers (Google Drive, Dropbox, OneDrive) and iCloud Drive keep their files in the home folder, but
        // answer for them like a server.
        if let library = parts.firstIndex(of: "Library"), library + 1 < parts.count {
            switch parts[library + 1] {
            case "CloudStorage" where library + 2 < parts.count: return prefix(library + 3)
            case "Mobile Documents": return prefix(library + 2)
            default: break
            }
        }
        // The startup disk is several volumes, all under /System/Volumes but the first.
        let path = url.path
        return mounts().filter { path == $0 || path.hasPrefix($0 + "/") }.max { $0.count < $1.count } ?? startup
    }

    private enum Mounts {
        private static let cached = OSAllocatedUnfairLock(
            initialState: (paths: [String](), readAt: ContinuousClock.Instant?.none))

        /// Read again after a second: a large drop asks once per file.
        static var current: [String] {
            cached.withLock { cached in
                if let readAt = cached.readAt, .now - readAt < .seconds(1) { return cached.paths }
                cached = (read(), .now)
                return cached.paths
            }
        }

        /// `MNT_NOWAIT`: what the system knows already, without asking any volume.
        private static func read() -> [String] {
            let count = getfsstat(nil, 0, MNT_NOWAIT)
            guard count > 0 else { return [] }
            var mounts = [Darwin.statfs](repeating: Darwin.statfs(), count: Int(count) + 4)
            let size = Int32(mounts.count * MemoryLayout<statfs>.stride)
            let filled = getfsstat(&mounts, size, MNT_NOWAIT)
            return mounts.prefix(max(0, Int(filled))).map { mount in
                withUnsafeBytes(of: mount.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            }.filter { $0 != startup && !$0.hasPrefix("/System/") }
        }
    }
}

/// Which volumes answer, and when to try again those that don't. Pure: the times are inputs.
///
/// While a volume answers, its reads go one call at a time: a call reads many files in turn, and a volume that stops
/// answering then holds one thread, not one per file. A call that takes longer than its caller waits marks the volume
/// unresponsive, and its waiting reads are held back. They are tried again after `firstRetry`, then twice as long each
/// time it still doesn't answer, up to `longestRetry`, beside the call still stuck; or at once when a stuck call comes
/// back with an answer.
public struct VolumeHealth: Sendable {
    public static let firstRetry: Duration = .seconds(2)
    public static let longestRetry: Duration = .seconds(60)
    /// Calls that may be stuck on one volume at once: the one that found it unresponsive, and the one trying again.
    public static let callLimit = 2

    public enum Turn: Equatable, Sendable {
        /// A call may start now.
        case start
        /// One is running; the next starts once it ends.
        case wait
        /// The volume doesn't answer: try again then.
        case retry(at: ContinuousClock.Instant)
    }

    private struct Volume {
        /// Calls running within their time.
        var running = 0
        /// Calls that timed out and haven't come back: they hold a thread each, whether the volume answers or not.
        var stuck = 0
        /// When the volume may be tried again; `nil` while it answers.
        var retryAt: ContinuousClock.Instant?
        var nextDelay = VolumeHealth.firstRetry
        /// A call started since the volume stopped answering, to see whether it answers again.
        var trying = false

        var isIdle: Bool {
            running <= 0 && stuck <= 0 && retryAt == nil && nextDelay == VolumeHealth.firstRetry
        }

        mutating func holdBack(at now: ContinuousClock.Instant) {
            retryAt = now + nextDelay
            nextDelay = min(nextDelay * 2, VolumeHealth.longestRetry)
            trying = false
        }

        mutating func answers() {
            retryAt = nil
            nextDelay = VolumeHealth.firstRetry
            trying = false
        }
    }

    private var volumes: [String: Volume] = [:]

    public init() {}

    public func turn(of volume: String, at now: ContinuousClock.Instant) -> Turn {
        let state = volumes[volume] ?? Volume()
        // Calls stuck from before don't hold up a volume that answers again, but they count against the limit.
        let full = state.running + state.stuck >= Self.callLimit
        guard let retryAt = state.retryAt else { return state.running == 0 && !full ? .start : .wait }
        if now < retryAt { return .retry(at: retryAt) }
        return state.trying || state.running > 0 || full ? .wait : .start
    }

    /// Whether the volume stopped answering and hasn't answered since.
    public func isUnresponsive(_ volume: String) -> Bool {
        volumes[volume]?.retryAt != nil
    }

    public mutating func started(_ volume: String) {
        update(volume) {
            $0.running += 1
            if $0.retryAt != nil {
                $0.trying = true
            }
        }
    }

    /// A call came back in time: the volume answers.
    public mutating func answered(_ volume: String) {
        update(volume) {
            $0.running -= 1
            $0.answers()
        }
    }

    /// A call is taking longer than its caller waits. It is still running, and counted as stuck.
    public mutating func timedOut(_ volume: String, at now: ContinuousClock.Instant) {
        update(volume) {
            $0.running -= 1
            $0.stuck += 1
            $0.holdBack(at: now)
        }
    }

    /// A call came back quickly, saying the volume can't be reached.
    public mutating func failed(_ volume: String, at now: ContinuousClock.Instant) {
        update(volume) {
            $0.running -= 1
            $0.holdBack(at: now)
        }
    }

    /// One read gave up after repeated unreachable errors: lets the next waiting file probe the volume immediately
    /// without resetting `nextDelay`, so a truly dead volume keeps backing off instead of retrying every `firstRetry`.
    public mutating func gaveUp(_ volume: String, late: Bool = false) {
        update(volume) {
            if late {
                $0.stuck -= 1
            } else {
                $0.running -= 1
            }
            if !late || $0.stuck == 0 {
                $0.retryAt = nil
                $0.trying = false
            }
        }
    }

    /// A call that timed out came back after all: `answering` when it brought an answer, so the volume is back, and
    /// not when it only says the volume can't be reached.
    public mutating func returnedLate(_ volume: String, at now: ContinuousClock.Instant, answering: Bool) {
        update(volume) {
            $0.stuck -= 1
            if answering {
                $0.answers()
            }
        }
    }

    /// Volumes it keeps state for; for tests.
    var trackedCount: Int { volumes.count }

    private mutating func update(_ volume: String, _ change: (inout Volume) -> Void) {
        var state = volumes[volume] ?? Volume()
        change(&state)
        assert(state.running >= 0 && state.stuck >= 0, "A call ended that never started")
        // Nothing to remember about a volume that answers and has nothing running.
        volumes[volume] = state.isIdle ? nil : state
    }
}
