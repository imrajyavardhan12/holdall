import AppKit
import ShelfCore

/// "Add to Holdall Shelf" in the Services menu (ADR 0017), and where the share extension sends what was shared
/// (ADR 0019). What was sent is read as a drop is, and opens a new shelf
/// where Settings says new shelves open. Any app can call a service, so at most `limiter.limit` in any
/// `limiter.window` seconds open one; refusals are logged, and reported to the sender, never with a sound.
@MainActor
final class ServiceProvider: NSObject {
    /// The `NSMessage` this build's `Info.plist` declares for the service.
    static let message = "addToShelf"
    /// The pasteboard the share extension sends (ADR 0019), named after the extension. Any app could send one by
    /// this name, so a share is limited as every service is.
    static let sharePasteboard = NSPasteboard.Name("\(Bundle.main.bundleIdentifier ?? "").Share")
    static let shareRefusalType = NSPasteboard.PasteboardType("\(sharePasteboard.rawValue).refused")

    /// What became of a service request, for the log.
    enum Outcome: CustomStringConvertible {
        case opened(String)
        case refused(String)

        var description: String {
            switch self {
            case .opened(let content): "opened a shelf holding \(content)"
            case .refused(let reason): "refused: \(reason)"
            }
        }
    }

    private let coordinator: ShelfCoordinator
    private var limiter = LinkRateLimiter()

    init(coordinator: ShelfCoordinator) {
        self.coordinator = coordinator
    }

    /// Called by AppKit, on the main thread, for the `addToShelf` message.
    @objc func addToShelf(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let outcome = receive(pasteboard)
        if case .refused(let reason) = outcome {
            error.pointee = "Holdall: \(reason)" as NSString
        }
    }

    @discardableResult
    func receive(_ pasteboard: NSPasteboard) -> Outcome {
        let outcome = open(pasteboard)
        let shared = pasteboard.name == Self.sharePasteboard
        // The share extension's pasteboard is kept by the system until someone empties it, and what it held is on a
        // shelf now, or refused: then the reason is left for the extension, which tells the app that shared.
        if shared {
            pasteboard.clearContents()
            if case .refused(let reason) = outcome { pasteboard.setString(reason, forType: Self.shareRefusalType) }
        }
        Log.services.notice(
            "\(shared ? "Share" : "Service", privacy: .public) \(outcome.description, privacy: .public)")
        return outcome
    }

    private func open(_ pasteboard: NSPasteboard) -> Outcome {
        // Read first: a service that sent nothing a shelf takes doesn't count against the limit. Not a drag, so a
        // promise on it would never be answered.
        guard let content = DroppedContent.read(from: pasteboard, includingPromises: false) else {
            return .refused("nothing a shelf takes")
        }
        guard limiter.admit(at: ProcessInfo.processInfo.systemUptime) else {
            return .refused("more than \(limiter.limit) services in \(Int(limiter.window)) s")
        }
        coordinator.openShelf(holding: content, at: nil)
        return .opened(content.kind)
    }
}
