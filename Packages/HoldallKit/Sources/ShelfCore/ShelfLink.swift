import Foundation

/// Reads `holdall://` links (ADR 0016). Any app or web page can send one, so parsing is strict and every size is
/// bounded: a link means one command, or it is refused with a reason.
///
///     holdall://new
///     holdall://reopen
///     holdall://show?name=Invoices            (or id=<UUID>)
///     holdall://add?text=Hello                (or url=https://…, repeated; id=<UUID> for a pinned shelf)
public enum ShelfLink {
    /// Longest link read at all, in bytes as sent: 100,000 characters of percent-encoded text fit.
    public static let maximumLength = 1_048_576
    /// Longest text added, in characters.
    public static let maximumTextLength = 100_000
    /// Most links one command adds.
    public static let maximumLinkCount = 20
    /// Longest web link added, in bytes.
    public static let maximumLinkLength = 2_048

    /// Why a link was refused. Descriptions name what was wrong, never what was sent, so they can be logged publicly.
    public enum Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        case tooLong
        case wrongScheme
        /// A user, password, port or path, which no command takes; or a link that can't be taken apart.
        case malformed
        case unknownCommand
        /// A parameter that may be given once was given more than once.
        case repeated(String)
        case missing(String)
        case textAndLinks
        case emptyText
        case textTooLong
        case tooManyLinks
        /// Not an `http` or `https` link with a host, or longer than `maximumLinkLength`.
        case invalidLink
        case invalidID
        case emptyName
        /// Adding to a pinned shelf by its name, which a page could guess, instead of the id Copy Link gives.
        case addingByName

        public var description: String {
            switch self {
            case .tooLong: "link too long"
            case .wrongScheme: "not this app's scheme"
            case .malformed: "malformed link"
            case .unknownCommand: "unknown command"
            case .repeated(let parameter): "parameter \(parameter) given more than once"
            case .missing(let parameters): "missing \(parameters)"
            case .textAndLinks: "both text and links"
            case .emptyText: "empty text"
            case .textTooLong: "text too long"
            case .tooManyLinks: "too many links"
            case .invalidLink: "not a web link"
            case .invalidID: "id is not a UUID"
            case .emptyName: "empty shelf name"
            case .addingByName: "adding to a pinned shelf takes its id (Copy Link), not its name"
            }
        }
    }

    /// Reads `url` as a command, if its scheme is `scheme` (case aside, as schemes are compared).
    public static func parse(_ url: URL, scheme: String) -> Result<ShelfCommand, Refusal> {
        guard url.absoluteString.utf8.count <= maximumLength else { return .failure(.tooLong) }
        guard url.scheme?.lowercased() == scheme.lowercased() else { return .failure(.wrongScheme) }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.percentEncodedUser == nil, components.percentEncodedPassword == nil, components.port == nil
        else { return .failure(.malformed) }
        guard let command = components.percentEncodedHost.flatMap({ Command(rawValue: $0.lowercased()) }) else {
            return .failure(.unknownCommand)
        }
        guard ["", "/"].contains(components.percentEncodedPath) else { return .failure(.malformed) }
        // `URLQueryItem` hands a broken escape (`%ZZ`, a lone `%`, bytes that aren't UTF-8) back as it was written.
        let isDecodable = { (part: String?) in part.map { $0.removingPercentEncoding != nil } ?? true }
        guard (components.percentEncodedQueryItems ?? []).allSatisfy({ isDecodable($0.name) && isDecodable($0.value) })
        else { return .failure(.malformed) }

        let parameters = Parameters(components.queryItems ?? [])
        switch command {
        case .new:
            return .success(.newShelf)
        case .reopen:
            return .success(.reopenLastShelf)
        case .show:
            return reference(parameters, nameKey: "name").flatMap { reference in
                guard let reference else { return .failure(.missing("name or id")) }
                return .success(.showPinned(reference))
            }
        case .add:
            // Only by id: content put on a shelf the user keeps is trusted for being there.
            guard parameters.all("shelf").isEmpty, parameters.all("name").isEmpty else {
                return .failure(.addingByName)
            }
            return pinnedID(parameters).flatMap { id in
                content(parameters).map { .add($0, toPinned: id) }
            }
        }
    }

    /// The link that shows the pinned shelf `id`, as its menu's Copy Link gives it.
    public static func showing(_ id: UUID, scheme: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = Command.show.rawValue
        components.queryItems = [URLQueryItem(name: "id", value: id.uuidString)]
        guard let url = components.url else { preconditionFailure("A scheme, a word and a UUID make a URL") }
        return url
    }

    private enum Command: String {
        case new, reopen, show, add
    }

    /// Query values by name. Names are compared exactly; an item without `=` has an empty value.
    private struct Parameters {
        let items: [URLQueryItem]

        init(_ items: [URLQueryItem]) {
            self.items = items
        }

        func all(_ name: String) -> [String] {
            items.filter { $0.name == name }.map { $0.value ?? "" }
        }

        /// The value of a parameter that may be given at most once.
        func single(_ name: String) -> Result<String?, Refusal> {
            let values = all(name)
            return values.count > 1 ? .failure(.repeated(name)) : .success(values.first)
        }
    }

    /// The pinned shelf `id` names, or `nil` when it isn't given.
    private static func pinnedID(_ parameters: Parameters) -> Result<UUID?, Refusal> {
        parameters.single("id").flatMap { id in
            guard let id else { return .success(nil) }
            return UUID(uuidString: id).map { .success($0) } ?? .failure(.invalidID)
        }
    }

    /// The pinned shelf named by `id` and `nameKey`, or `nil` when neither is given.
    private static func reference(_ parameters: Parameters, nameKey: String) -> Result<ShelfReference?, Refusal> {
        pinnedID(parameters).flatMap { uuid in
            parameters.single(nameKey).flatMap { name in
                if let name, ShelfLabel.tidied(name) == nil { return .failure(.emptyName) }
                guard uuid != nil || name != nil else { return .success(nil) }
                return .success(ShelfReference(id: uuid, name: name))
            }
        }
    }

    private static func content(_ parameters: Parameters) -> Result<ShelfCommand.Content, Refusal> {
        parameters.single("text").flatMap { text in
            let links = parameters.all("url")
            switch (text, links.isEmpty) {
            case (nil, true):
                return .failure(.missing("text or url"))
            case (.some, false):
                return .failure(.textAndLinks)
            case (.some(let text), true):
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.emptyText) }
                guard text.count <= maximumTextLength else { return .failure(.textTooLong) }
                return .success(.text(text))
            case (nil, false):
                guard links.count <= maximumLinkCount else { return .failure(.tooManyLinks) }
                let urls = links.compactMap(webLink)
                guard urls.count == links.count else { return .failure(.invalidLink) }
                return .success(.webLinks(urls))
            }
        }
    }

    /// `string` as an `http` or `https` URL with a host, the links a drop takes (`DroppedContent`).
    private static func webLink(_ string: String) -> URL? {
        guard string.utf8.count <= maximumLinkLength, let url = URL(string: string),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host(percentEncoded: true), !host.isEmpty
        else { return nil }
        return url
    }
}
