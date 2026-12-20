#if DEBUG
    import Foundation

    /// Logs the `… check ok` and `UNEXPECTED` lines that `Scripts/qa/check-app.sh` reads. Debug builds only.
    struct DebugCheck {
        let name: String

        func callAsFunction(_ what: String, _ passed: Bool, _ detail: String = "") {
            Log.app.notice(
                "\(name, privacy: .public) check \(passed ? "ok" : "UNEXPECTED", privacy: .public) \(what, privacy: .public): \(detail, privacy: .public)"
            )
        }

        /// - Returns: Whether `isDone` was true in time.
        @MainActor
        static func wait(seconds: Double, until isDone: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 20) {
                if isDone() { return true }
                try? await Task.sleep(for: .seconds(0.05))
            }
            return isDone()
        }
    }
#endif
