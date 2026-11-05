import AppIntents
import AppKit
import ShelfCore

// Shortcuts actions (ADR 0018). Each only reaches the coordinator through `ShelfIntentHost` and says what went wrong:
// the person running a shortcut is there to read it, unlike a link's sender.

/// How actions reach the app. One can arrive while Holdall is launching: it waits for launching to finish.
@MainActor
enum ShelfIntentHost {
    private static var coordinator: ShelfCoordinator?
    private static var waiting: [CheckedContinuation<ShelfCoordinator, Never>] = []
    private static var lastAction: ContinuousClock.Instant?

    static func launchingFinished(_ coordinator: ShelfCoordinator) {
        self.coordinator = coordinator
        waiting.forEach { $0.resume(returning: coordinator) }
        waiting = []
    }

    /// Whether an action has asked for the shelves since then, which means Shortcuts sent a reopen event (`ReopenEvent`).
    static func actionStarted(since instant: ContinuousClock.Instant) -> Bool {
        lastAction.map { $0 >= instant } ?? false
    }

    static func shelves() async -> ShelfCoordinator {
        lastAction = .now
        if let coordinator { return coordinator }
        return await withCheckedContinuation { waiting.append($0) }
    }
}

enum ShelfActionError: Error, CustomLocalizedStringResourceConvertible {
    case nothingToAdd
    case noWebLinks
    case someUnreadable(Int)
    case someNotWebLinks(Int)
    case filesUnreadable
    case filesDidNotAnswer
    case noRecentShelf
    case noSuchPinnedShelf(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .nothingToAdd: "There is nothing to add to a shelf."
        case .noWebLinks: "Only web links can go on a shelf this way."
        case .someUnreadable(let count): "The rest were added, but Holdall couldn't read \(count) of the items."
        case .someNotWebLinks(let count): "The web links were added, but \(count) of the links aren't web links."
        case .filesUnreadable: "Holdall couldn't read those items."
        case .filesDidNotAnswer: "Those items didn't answer in time. A drive they are on may be asleep."
        case .noRecentShelf: "There is no recent shelf to reopen."
        case .noSuchPinnedShelf(let name): "There is no pinned shelf called \(name)."
        }
    }
}

struct NewShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "New Shelf"
    static let description = IntentDescription("Opens an empty shelf where Settings says new shelves open.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await ShelfIntentHost.shelves().openShelf()
        return .result()
    }
}

struct AddToShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Shelf"
    static let description = IntentDescription(
        "Puts files, folders, text and pictures on a new shelf, or on a pinned shelf.")
    static let openAppWhenRun = false

    @Parameter(title: "Items")
    var items: [IntentFile]

    @Parameter(title: "Pinned Shelf", description: "Leave this empty for a new shelf.")
    var shelf: PinnedShelfEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$items) to \(\.$shelf)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let shelves = await ShelfIntentHost.shelves()
        guard !items.isEmpty else { throw ShelfActionError.nothingToAdd }
        if let shelf, shelves.pinnedShelfID(matching: ShelfReference(id: shelf.id)) == nil {
            throw ShelfActionError.noSuchPinnedShelf(shelf.name)
        }
        let files = items.map { file in
            ShortcutFile(fileURL: file.fileURL, name: file.filename, data: { file.data })
        }
        let delivery: ShortcutFiles.Delivery
        do {
            delivery = try await shelves.receive(files)
        } catch {
            throw ShelfActionError.filesDidNotAnswer
        }
        let asThemselves = delivery.items.filter { $0.origin == .userFile }.count
        Log.shelf.notice(
            "Shortcut added \(asThemselves, privacy: .public) item(s) as themselves, \(delivery.items.count - asThemselves, privacy: .public) stored, \(delivery.failed, privacy: .public) unreadable"
        )
        guard !delivery.items.isEmpty else { throw ShelfActionError.filesUnreadable }
        if let shelf {
            // It may have been unpinned while the files were read.
            guard shelves.add(delivery, toPinned: shelf.id) else {
                throw ShelfActionError.noSuchPinnedShelf(shelf.name)
            }
        } else {
            shelves.openShelf(holding: delivery)
        }
        if delivery.failed > 0 { throw ShelfActionError.someUnreadable(delivery.failed) }
        return .result()
    }
}

/// A link passed to Add to Shelf's files isn't a file: Shortcuts tries to turn it into one, and didn't get there. This
/// takes the address itself, and goes where dropped links go, with their titles and previews.
struct AddLinksToShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Links to Shelf"
    static let description = IntentDescription("Puts web links on a new shelf, or on a pinned shelf.")
    static let openAppWhenRun = false

    @Parameter(title: "Links")
    var links: [URL]

    @Parameter(title: "Pinned Shelf", description: "Leave this empty for a new shelf.")
    var shelf: PinnedShelfEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$links) to \(\.$shelf)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let shelves = await ShelfIntentHost.shelves()
        let webLinks = ShortcutFiles.webLinks(in: links)
        guard !webLinks.isEmpty else { throw ShelfActionError.noWebLinks }
        if let shelf {
            guard shelves.add(.webLinks(webLinks), toPinned: shelf.id, quietly: false) else {
                throw ShelfActionError.noSuchPinnedShelf(shelf.name)
            }
        } else {
            shelves.openShelf(holding: .webLinks(webLinks), at: nil)
        }
        let skipped = links.count - webLinks.count
        if skipped > 0 { throw ShelfActionError.someNotWebLinks(skipped) }
        return .result()
    }
}

struct ShowPinnedShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Pinned Shelf"
    static let description = IntentDescription("Shows a pinned shelf, or brings it to the front.")
    static let openAppWhenRun = false

    @Parameter(title: "Pinned Shelf")
    var shelf: PinnedShelfEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$shelf)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let shelves = await ShelfIntentHost.shelves()
        guard shelves.pinnedShelfID(matching: ShelfReference(id: shelf.id)) != nil else {
            throw ShelfActionError.noSuchPinnedShelf(shelf.name)
        }
        shelves.showPinned(id: shelf.id)
        return .result()
    }
}

struct ReopenLastShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Reopen Last Shelf"
    static let description = IntentDescription("Reopens the most recently closed shelf.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        guard await ShelfIntentHost.shelves().restoreMostRecent() else { throw ShelfActionError.noRecentShelf }
        return .result()
    }
}

struct CloseAllShelvesIntent: AppIntent {
    static let title: LocalizedStringResource = "Close All Shelves"
    static let description = IntentDescription(
        "Closes every shelf. Pinned ones stay pinned, and the rest stay in Recent.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await ShelfIntentHost.shelves().closeAll()
        return .result()
    }
}

/// A pinned shelf, as Shortcuts lists and remembers it: by id, so a renamed shelf stays chosen.
struct PinnedShelfEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Pinned Shelf"
    static let defaultQuery = PinnedShelfQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct PinnedShelfQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PinnedShelfEntity] {
        await all().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [PinnedShelfEntity] {
        await all().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PinnedShelfEntity] {
        await all()
    }

    @MainActor
    private func all() async -> [PinnedShelfEntity] {
        (await ShelfIntentHost.shelves().pinnedShelves ?? []).map { pinned in
            PinnedShelfEntity(id: pinned.shelf.id, name: pinned.shelf.label.name ?? "Unnamed shelf")
        }
    }
}

/// Offered to Spotlight and Siri with no setup.
struct HoldallShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NewShelfIntent(), phrases: ["New shelf in \(.applicationName)"], shortTitle: "New Shelf",
            systemImageName: "tray")
        AppShortcut(
            intent: ReopenLastShelfIntent(), phrases: ["Reopen last shelf in \(.applicationName)"],
            shortTitle: "Reopen Last Shelf", systemImageName: "arrow.uturn.backward")
    }
}

/// App Intents refuse an app without a team (ADR 0018), and the reason is otherwise far from what the user sees.
enum SigningCheck {
    static func logIfThereIsNoTeam() {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
            SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
                == errSecSuccess,
            let information = information as? [String: Any]
        else { return }
        if information[kSecCodeInfoTeamIdentifier as String] == nil {
            Log.app.notice("This build has no team, so Shortcuts actions won't reach it (ADR 0018)")
        }
    }
}
