#if DEBUG
    import Foundation
    import os

    /// Makes reads of a folder block, as reads of a volume that stopped answering do, for `-HoldallDebugHung`: files
    /// in it count as a volume of their own, and reads of them through `VolumeReads` wait until it answers again. Or
    /// makes each take a while, as on a slow drive.
    enum DebugHangingVolume {
        private struct State {
            var folder: String?
            var hangs = false
            var delay: TimeInterval = 0
            var blocked = 0
        }

        private static let state = OSAllocatedUnfairLock(initialState: State())
        private static let answered = NSCondition()

        static let volumeName = "debug-hanging-volume"

        /// Files in `folder` hang from now on, until `answer()`.
        static func hang(_ folder: URL) {
            state.withLock {
                $0.folder = folder.standardizedFileURL.path + "/"
                $0.hangs = true
            }
        }

        /// Each read of a file in `folder` takes `delay` seconds from now on, until `forget()`.
        static func slow(_ folder: URL, by delay: TimeInterval) {
            state.withLock {
                $0.folder = folder.standardizedFileURL.path + "/"
                $0.delay = delay
            }
        }

        /// The folder answers again, and reads blocked in it go on.
        static func answer() {
            state.withLock { $0.hangs = false }
            answered.lock()
            answered.broadcast()
            answered.unlock()
        }

        /// The folder is an ordinary one again.
        static func forget() {
            answer()
            state.withLock {
                $0.folder = nil
                $0.delay = 0
            }
        }

        /// Reads blocked in the folder now.
        static var blockedCount: Int { state.withLock { $0.blocked } }

        static func volume(of url: URL) -> String? {
            let folder = state.withLock { $0.folder }
            guard let folder, (url.standardizedFileURL.path + "/").hasPrefix(folder) else { return nil }
            return volumeName
        }

        static func pause(reading url: URL) {
            guard volume(of: url) != nil else { return }
            let delay = state.withLock { $0.delay }
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            answered.lock()
            defer { answered.unlock() }
            guard state.withLock({ $0.hangs }) else { return }
            state.withLock { $0.blocked += 1 }
            defer { state.withLock { $0.blocked -= 1 } }
            // A minute at most, so a check that fails can't leave threads parked for good.
            let giveUp = Date(timeIntervalSinceNow: 60)
            while state.withLock({ $0.hangs }), answered.wait(until: giveUp) {}
        }
    }
#endif
