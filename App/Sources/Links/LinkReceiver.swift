import AppKit
import ShelfCore

/// Carries out `holdall://` links (ADR 0016). What a link means is decided by `ShelfLink`; this only checks the
/// setting and the rate limit, then does what the command says. Links come from anywhere, so refusals are logged
/// without a sound, and content only ever as private.
@MainActor
final class LinkReceiver {
    /// The scheme this build's links use, from its `Info.plist`: `holdall`, or `holdall-debug` for Debug builds.
    static let scheme: String? = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        return (types?.first?["CFBundleURLSchemes"] as? [String])?.first
    }()

    /// What became of a link, for the log.
    enum Outcome: CustomStringConvertible {
        case carriedOut(String)
        case refused(String)

        var description: String {
            switch self {
            case .carriedOut(let command): "carried out \(command)"
            case .refused(let reason): "refused: \(reason)"
            }
        }
    }

    private let coordinator: ShelfCoordinator
    private let preferences: Preferences
    private var limiter = LinkRateLimiter()

    init(coordinator: ShelfCoordinator, preferences: Preferences) {
        self.coordinator = coordinator
        self.preferences = preferences
    }

    @discardableResult
    func receive(_ url: URL) -> Outcome {
        let outcome = carryOut(url)
        Log.links.notice("Link \(outcome.description, privacy: .public)")
        return outcome
    }

    private func carryOut(_ url: URL) -> Outcome {
        guard let scheme = Self.scheme else { return .refused("this build declares no link scheme") }
        guard preferences.acceptsLinks else { return .refused("links are turned off in Settings") }
        let command: ShelfCommand
        switch ShelfLink.parse(url, scheme: scheme) {
        case .success(let parsed): command = parsed
        case .failure(let refusal): return .refused(refusal.description)
        }
        // What the command acts on is looked up first: one refused for naming nothing doesn't count against the limit.
        let action: () -> Void
        switch command {
        case .newShelf:
            action = { [coordinator] in coordinator.openShelf() }
        case .reopenLastShelf:
            guard coordinator.canRestore else { return .refused("reopen: no recent shelf to reopen") }
            // Reopens only a shelf with every item within reach, and logs it when not.
            action = { [coordinator] in coordinator.reopenMostRecentForLink() }
        case .showPinned(let reference):
            guard let id = coordinator.pinnedShelfID(matching: reference) else {
                return .refused("show: no such pinned shelf")
            }
            action = { [coordinator] in coordinator.showPinned(id: id, quietly: true) }
        case .add(let content, toPinned: nil):
            action = { [coordinator] in coordinator.openShelf(holding: DroppedContent(content), at: nil) }
        case .add(let content, toPinned: let id?):
            guard coordinator.pinnedShelfID(matching: ShelfReference(id: id)) != nil else {
                return .refused("\(command.name): no such pinned shelf")
            }
            action = { [coordinator] in coordinator.add(DroppedContent(content), toPinned: id) }
        }
        guard limiter.admit(at: ProcessInfo.processInfo.systemUptime) else {
            return .refused("\(command.name): more than \(limiter.limit) links in \(Int(limiter.window)) s")
        }
        action()
        return .carriedOut(command.name)
    }
}

extension DroppedContent {
    /// What a command adds, as a drop of the same content would be.
    init(_ content: ShelfCommand.Content) {
        switch content {
        case .text(let text): self = .text(text)
        case .webLinks(let urls): self = .webLinks(urls)
        }
    }
}
