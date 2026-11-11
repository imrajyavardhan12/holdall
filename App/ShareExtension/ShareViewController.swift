import AppKit
import ShelfCore
import os

/// "Holdall" in the Share menu (ADR 0019). It shows nothing: it loads what was shared, puts it on a pasteboard and
/// sends that to the app's "Add to Holdall Shelf" service (ADR 0017), which reads it as a drop. A pasteboard carries
/// the sharing app's access to its files across, so the shelf holds the originals and nothing is copied or left
/// behind. What a share becomes is decided in `ShareOffer` (`ShelfCore`).
final class ShareViewController: NSViewController {
    private static let appIdentifier = Bundle.main.object(forInfoDictionaryKey: "HoldallAppIdentifier") as? String ?? ""
    private static let serviceName = Bundle.main.object(forInfoDictionaryKey: "HoldallServiceName") as? String ?? ""
    /// The app's own log, so one `log show` has both sides of a share.
    private let log = Logger(subsystem: ShareViewController.appIdentifier, category: "share")

    /// One pasteboard, named after this extension: the app empties it once it has read it (`ServiceProvider`), so
    /// nothing is left with the system however this extension ends.
    private var sharePasteboard: NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name(Bundle.main.bundleIdentifier ?? Self.appIdentifier))
    }
    /// Where the app says why it refused a share; `ServiceProvider.shareRefusalType` in the app.
    private static let refusalType = NSPasteboard.PasteboardType(
        "\(Bundle.main.bundleIdentifier ?? appIdentifier).refused")

    private var providers: [NSItemProvider] = []
    private var offers: [Int: ShareOffer] = [:]
    private var waiting = 0
    private var itemText: String?

    override func loadView() {
        view = NSView(frame: .zero)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        providers = items.flatMap { $0.attachments ?? [] }
        itemText = items.compactMap { $0.attributedContentText?.string }.first { !$0.isEmpty }
        log.notice("Share began: \(self.providers.count, privacy: .public) item(s)")
        waiting = providers.count
        if providers.isEmpty { return forward() }
        for (index, provider) in providers.enumerated() {
            load(ShareOffer.Kind.offered(by: provider.registeredTypeIdentifiers)[...], at: index)
        }
    }

    /// Asks item `index` for the first of `kinds`, and for the next when that gives nothing a shelf takes.
    private func load(_ kinds: ArraySlice<ShareOffer.Kind>, at index: Int) {
        guard let kind = kinds.first else { return loaded(nil, at: index) }
        let rest = kinds.dropFirst()
        // The answer comes on a queue of the system's; only values that may cross threads leave the closure.
        providers[index].loadItem(forTypeIdentifier: kind.typeIdentifier, options: nil) { [weak self] value, _ in
            let offer = Self.sendable(value).flatMap { ShareOffer(loaded: $0, as: kind) }
            Task { @MainActor in
                if let offer { self?.loaded(offer, at: index) } else { self?.load(rest, at: index) }
            }
        }
    }

    nonisolated private static func sendable(_ value: (any NSSecureCoding)?) -> ShareOffer.Loaded? {
        switch value {
        case let url as URL: .url(url)
        case let data as Data: .data(data)
        case let string as String: .string(string)
        case let text as NSAttributedString: .string(text.string)
        case let image as NSImage: image.tiffRepresentation.map { .picture($0) }
        default: nil
        }
    }

    private func loaded(_ offer: ShareOffer?, at index: Int) {
        offers[index] = offer
        waiting -= 1
        if waiting == 0 { forward() }
    }

    private func forward() {
        let ordered = offers.sorted { $0.key < $1.key }.map(\.value)
        guard let content = ShareOffer.forwarded(ordered, itemText: itemText) else {
            return finish(failure: "There was nothing in this share a shelf takes.")
        }
        let pasteboard = sharePasteboard
        pasteboard.clearContents()
        let what: String
        switch content {
        case .files(let urls):
            pasteboard.writeObjects(urls as [NSURL])
            what = "\(urls.count) file(s)"
        case .image(let data, let type):
            pasteboard.setData(data, forType: NSPasteboard.PasteboardType(type))
            what = "a picture"
        case .links(let urls):
            pasteboard.writeObjects(urls as [NSURL])
            what = "\(urls.count) link(s)"
        case .text(let text):
            pasteboard.setString(text, forType: .string)
            what = "text"
        }
        log.notice("Share forwarding \(what, privacy: .public)")
        whenTheAppIsRunning { [weak self] in self?.send(triesLeft: 20) }
    }

    private var appHasLaunched: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.appIdentifier)
            .contains { $0.isFinishedLaunching }
    }

    /// A service sent while the app isn't running never arrives, and the system ends this extension (measured,
    /// ADR 0019): so the app is opened first, behind whatever is in front, and the share waits for it.
    private func whenTheAppIsRunning(_ then: @escaping @MainActor () -> Void) {
        if appHasLaunched { return then() }
        // Contents/PlugIns/HoldallShare.appex, inside the app.
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        log.notice("Share is opening the app")
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { [weak self] _, error in
            let failure = error?.localizedDescription
            Task { @MainActor in
                if let failure {
                    self?.log.error("Share couldn't open the app: \(failure, privacy: .public)")
                    self?.finish(failure: "Holdall couldn't be opened.")
                } else {
                    self?.waitForLaunch(checksLeft: 100, then: then)
                }
            }
        }
    }

    private func waitForLaunch(checksLeft: Int, then: @escaping @MainActor () -> Void) {
        // Past ten seconds the service is tried anyway: it has its own retries.
        if appHasLaunched || checksLeft == 0 { return then() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.waitForLaunch(checksLeft: checksLeft - 1, then: then)
        }
    }

    private func send(triesLeft: Int) {
        let pasteboard = sharePasteboard
        if NSPerformService(Self.serviceName, pasteboard) {
            // The app leaves its reason on the pasteboard when it refuses a share (too many at once, say). Read
            // here it is usually there already; if the app hasn't got to it yet, the app's log has it.
            if let reason = pasteboard.string(forType: Self.refusalType) {
                pasteboard.clearContents()
                return finish(failure: "Holdall didn't take this: \(reason).")
            }
            log.notice("Share sent")
            return finish(failure: nil)
        }
        guard triesLeft > 0 else {
            pasteboard.clearContents()
            log.error("Share failed: the service \(Self.serviceName, privacy: .public) didn't take it")
            return finish(failure: "Holdall didn't answer.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.send(triesLeft: triesLeft - 1)
        }
    }

    private func finish(failure: String?) {
        guard let failure else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }
        log.error("Share refused: \(failure, privacy: .public)")
        extensionContext?.cancelRequest(
            withError: NSError(
                domain: Self.appIdentifier, code: 1, userInfo: [NSLocalizedDescriptionKey: failure]))
    }
}
