import AppKit
import ShelfCore
import os

/// "Holdall" in the Share menu (ADR 0019). It shows nothing: it loads what was shared, puts it on a pasteboard and
/// sends that to the app's "Add to Holdall Shelf" service (ADR 0017), which reads it as a drop. A pasteboard carries
/// the sharing app's access to its files across, so the shelf holds the originals and nothing is left behind. Files
/// that won't last where they are, as those Photos shares, are sent whole instead (`SharedFile`). What a share becomes
/// is decided in `ShareOffer` (`ShelfCore`).
final class ShareViewController: NSViewController {
    private static let appIdentifier = Bundle.main.object(forInfoDictionaryKey: "HoldallAppIdentifier") as? String ?? ""
    private static let serviceName = Bundle.main.object(forInfoDictionaryKey: "HoldallServiceName") as? String ?? ""
    /// The app's own log, so one `log show` has both sides of a share.
    private let log = Logger(subsystem: ShareViewController.appIdentifier, category: "share")

    private static let shares = SharePasteboard(extensionID: Bundle.main.bundleIdentifier ?? "")
    private let pasteboard = shares.make()

    private var providers: [NSItemProvider] = []
    private var offers: [Int: ShareOffer] = [:]
    private var waiting = 0
    private let began = ContinuousClock.now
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
        if case .files(let urls) = content, urls.contains(where: SharedFile.needsCopy) {
            return forwardCopies(of: urls)
        }
        forward(content)
    }

    private func forward(_ content: ShareOffer.Forwarded) {
        switch content {
        case .files(let urls):
            send("\(urls.count) file(s)") { $0.writeObjects(urls as [NSURL]) }
        case .image(let data, let type):
            send("a picture") { $0.setData(data, forType: NSPasteboard.PasteboardType(type)) }
        case .links(let urls):
            send("\(urls.count) link(s)") { $0.writeObjects(urls as [NSURL]) }
        case .text(let text):
            send("text") { $0.setString(text, forType: .string) }
        }
    }

    private func forwardCopies(of urls: [URL]) {
        Task { [weak self] in
            let copies = await Task.detached { Result { try SharedFile.copies(of: urls) } }.value
            guard let self else { return }
            switch copies {
            case .success(nil):
                forward(.files(urls))
            case .success(let files?):
                send("\(files.count) copied file(s)") { SharedFile.write(files, to: $0) }
            case .failure(SharedFile.Refusal.tooLarge):
                finish(failure: "This is too large to share with Holdall. Drag it onto a shelf instead.")
            case .failure(let error):
                log.error("Share couldn't read a file: \(error.logCode, privacy: .public)")
                finish(failure: "Holdall couldn't read what was shared. Drag it onto a shelf instead.")
            }
        }
    }

    /// Writes only once the app can take it: were this extension ended while it waits, the system would keep the files.
    private func send(_ what: String, _ write: @escaping @MainActor (NSPasteboard) -> Bool) {
        whenTheAppIsRunning { [weak self] in
            guard let self else { return }
            pasteboard.clearContents()
            guard write(pasteboard) else { return finish(failure: "Holdall couldn't take this.") }
            log.notice("Share forwarding \(what, privacy: .public)")
            send(triesLeft: 20)
        }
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
            let failure = error?.logCode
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
        if NSPerformService(Self.serviceName, pasteboard) {
            // The app leaves its reason on the pasteboard when it refuses a share (too many at once, say). Read
            // here it is usually there already; if the app hasn't got to it yet, the app's log has it.
            if let reason = pasteboard.string(forType: Self.shares.refusalType) {
                return finish(failure: "Holdall didn't take this: \(reason).")
            }
            log.notice("Share sent")
            return finish(failure: nil)
        }
        guard triesLeft > 0 else {
            log.error("Share failed: the service \(Self.serviceName, privacy: .public) didn't take it")
            return finish(failure: "Holdall didn't answer.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.send(triesLeft: triesLeft - 1)
        }
    }

    private func finish(failure: String?) {
        guard let failure else {
            // The app may not have read the pasteboard yet, so letting go of it is up to the app.
            extensionContext?.completeRequest(returningItems: nil)
            return
        }
        pasteboard.releaseGlobally()
        log.error("Share refused: \(failure, privacy: .public)")
        let error = NSError(domain: Self.appIdentifier, code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
        Task {
            // Refused within milliseconds, the app that shared is told it worked (measured, ADR 0019).
            try? await Task.sleep(until: began + .milliseconds(500))
            extensionContext?.cancelRequest(withError: error)
        }
    }
}
