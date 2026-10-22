import Foundation
import ShelfCore
import os

/// Downloads a resource for link previews with hard safety limits.
///
/// - The body is capped while streaming: the transfer is cancelled the moment it exceeds the limit,
///   so a hostile server can't make the app buffer an unbounded response.
/// - Only public web hosts are contacted (``NetworkPolicy``). Each host is resolved and checked before
///   connecting, and every redirect is checked the same way.
/// - The address each connection actually reached is checked again once the transfer ends, and the
///   response is discarded if any hop landed on a non-public address (DNS rebinding; see ADR 0005).
/// - The session is ephemeral (no cookies, cache, or credentials) and lives for one request.
enum BoundedDownloader {
    enum Failure: Error, LocalizedError {
        case blockedDestination
        case tooLarge
        case httpStatus(Int)

        var errorDescription: String? {
            switch self {
            case .blockedDestination: "Destination is not a public web address"
            case .tooLarge: "Response exceeds the size limit"
            case .httpStatus(let code): "HTTP status \(code)"
            }
        }
    }

    static func fetch(
        _ url: URL,
        limit: Int,
        timeout: TimeInterval,
        headers: [String: String]
    ) async throws -> (Data, URLResponse) {
        // One budget for the lookup and the transfer together.
        let deadline = ContinuousClock.now + .seconds(timeout)
        guard try await isSafeDestination(url, before: deadline) else { throw Failure.blockedDestination }
        guard let remaining = deadline.secondsLeft() else { throw URLError(.timedOut) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = remaining
        configuration.timeoutIntervalForResource = remaining
        configuration.httpAdditionalHeaders = headers
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil

        let delegate = Delegate(limit: limit, deadline: deadline)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }

        // Made before cancellation can arrive. A task cancelled before `start` may report completing before
        // `start` runs; the delegate keeps that outcome for `start`.
        let task = session.dataTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
            delegate.endRedirectChecks()
        }
    }

    /// Syntactic check plus DNS resolution. An unresponsive DNS server can stall the lookup far longer than a
    /// preview is worth waiting for, so it gives up at `deadline`, including any wait for a turn.
    static func isSafeDestination(_ url: URL, before deadline: ContinuousClock.Instant) async throws -> Bool {
        guard NetworkPolicy.isAllowedPreviewURL(url), let host = url.host(percentEncoded: false) else { return false }
        do {
            return try await BlockingIO.nameResolution.run(until: deadline) {
                NetworkPolicy.hostResolvesToPublicAddresses(
                    host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
            }
        } catch is BlockingIO.TimedOut {
            throw URLError(.timedOut)
        }
    }

    /// Accumulates the body and enforces the limits. Callbacks arrive on the session's serial queue;
    /// all mutable state lives behind a lock so the type is genuinely `Sendable`.
    private final class Delegate: NSObject, URLSessionDataDelegate, Sendable {
        private struct State {
            var data = Data()
            var response: URLResponse?
            var failure: Error?
            /// Set once task metrics confirm that every direct connection reached a public address.
            var peersVerified = false
            /// The lookup deciding whether to follow a redirect, if one is under way.
            var redirectCheck: Task<Void, Never>?
            /// Set once the fetch is over: a redirect lookup starting after that is cancelled at once.
            var redirectChecksEnded = false
        }

        private let limit: Int
        /// The fetch's budget, which redirect lookups share.
        private let deadline: ContinuousClock.Instant
        private let state = OSAllocatedUnfairLock(initialState: State())
        /// Hands the outcome to `start`'s continuation, whether the task completes after `start` or before it
        /// (cancelled before it was ever resumed).
        private let outcome = Handoff<(Data, URLResponse)>()

        init(limit: Int, deadline: ContinuousClock.Instant) {
            self.limit = limit
            self.deadline = deadline
        }

        func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<(Data, URLResponse), Error>) {
            if outcome.wait(with: continuation) {
                task.resume()
            }
        }

        /// Ends any redirect lookup, now or as it starts, so it gives up its turn once the fetch is over.
        func endRedirectChecks() {
            let check = state.withLock {
                $0.redirectChecksEnded = true
                return $0.redirectCheck
            }
            check?.cancel()
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                fail(Failure.httpStatus(http.statusCode), completionHandler)
            } else if response.expectedContentLength > Int64(limit) {
                fail(Failure.tooLarge, completionHandler)
            } else {
                state.withLock { $0.response = response }
                completionHandler(.allow)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let exceeded = state.withLock { state -> Bool in
                state.data.append(data)
                if state.data.count > limit {
                    state.failure = Failure.tooLarge
                    return true
                }
                return false
            }
            if exceeded {
                dataTask.cancel()
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            // Not resolved on this serial queue: a stalled lookup would hold back the session's timeout and
            // cancellation, which are delivered here too.
            let deadline = deadline
            let check = Task {
                var failure: (any Error)? = Failure.blockedDestination
                if let target = request.url {
                    do {
                        if try await isSafeDestination(target, before: deadline) {
                            failure = nil
                        }
                    } catch is CancellationError {
                        // The fetch is over and has its own outcome; cancelling again is harmless.
                        completionHandler(nil)
                        task.cancel()
                        return
                    } catch {
                        failure = error
                    }
                }
                guard let failure else {
                    completionHandler(request)
                    return
                }
                state.withLock { $0.failure = failure }
                completionHandler(nil)
                task.cancel()
            }
            let ended = state.withLock {
                $0.redirectCheck = check
                return $0.redirectChecksEnded
            }
            if ended {
                check.cancel()
            }
        }

        /// URLSession delivers metrics before `didCompleteWithError`. Proxied hops are exempt: the
        /// proxy resolves the name, and the reported peer is the proxy itself, often on a private network.
        func urlSession(
            _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
        ) {
            let direct = metrics.transactionMetrics.filter {
                $0.resourceFetchType == .networkLoad && !$0.isProxyConnection
            }
            let verified = direct.allSatisfy { $0.remoteAddress.map(NetworkPolicy.isPublicAddress) ?? false }
            if !verified {
                let peers = direct.map { $0.remoteAddress ?? "unknown" }
                Log.shelf.error("Preview fetch reached a non-public address: \(peers, privacy: .public)")
            }
            state.withLock { $0.peersVerified = verified }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let result = state.withLock { state -> Result<(Data, URLResponse), Error> in
                if let failure = state.failure ?? error {
                    return .failure(failure)
                }
                guard state.peersVerified else { return .failure(Failure.blockedDestination) }
                guard let response = state.response else { return .failure(URLError(.badServerResponse)) }
                return .success((state.data, response))
            }
            // A lookup can outlive the task when the session's idle timeout ends it before the shared deadline.
            endRedirectChecks()
            outcome.finish(with: result)
        }

        private func fail(
            _ failure: Failure, _ completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            state.withLock { $0.failure = failure }
            completionHandler(.cancel)
        }
    }
}
