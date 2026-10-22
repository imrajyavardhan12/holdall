import Testing

/// Polls until `condition` holds, failing the test with `comment` instead of hanging it if it doesn't by `deadline`
/// (by default, ten seconds after the call).
///
/// Yields a few turns first, which is usually enough, then sleeps between checks: a loop that only yields keeps a
/// thread of Swift concurrency busy, and once tests running beside it keep every such thread busy, work they wait for
/// can't start.
func waitUntil(
    before deadline: ContinuousClock.Instant = .now + .seconds(10),
    checkingEvery interval: Duration = .milliseconds(10),
    _ comment: @autoclosure () -> Comment = "Gave up waiting", sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
) async throws {
    let turns = 10
    var checks = 0
    while !condition() {
        try #require(ContinuousClock.now < deadline, comment(), sourceLocation: sourceLocation)
        if checks < turns {
            await Task.yield()
        } else {
            try await Task.sleep(for: interval)
        }
        checks += 1
    }
}
