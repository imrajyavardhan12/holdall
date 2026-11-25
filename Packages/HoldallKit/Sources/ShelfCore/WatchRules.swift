import Foundation
import UniformTypeIdentifiers

/// What a watched folder puts on its shelf (ADR 0020): every new file, or those that meet all, or any, of its
/// criteria.
public struct WatchRules: Codable, Equatable, Sendable {
    public enum Match: String, Codable, CaseIterable, Sendable {
        case all
        case any
    }

    public var match: Match
    public var criteria: [WatchCriterion]

    public init(match: Match = .all, criteria: [WatchCriterion] = []) {
        self.match = match
        self.criteria = criteria
    }

    /// Every new file.
    public static let everything = WatchRules()
    /// Screenshots only, told by the mark macOS puts on them rather than by their name, which is in the user's
    /// language and can be changed.
    public static let screenshots = WatchRules(match: .all, criteria: [.screenshot(true)])

    public func matches(_ file: WatchedFile) -> Bool {
        guard !criteria.isEmpty else { return true }
        switch match {
        case .all: return criteria.allSatisfy { $0.matches(file) }
        case .any: return criteria.contains { $0.matches(file) }
        }
    }
}

/// How a name is compared, ignoring case.
public enum TextTest: String, Codable, CaseIterable, Sendable {
    case equals
    case notEquals
    case contains
    case notContains
    case beginsWith
    case endsWith
}

/// The kinds a criterion can name, as Finder groups files.
public enum FileKind: String, Codable, CaseIterable, Sendable {
    case picture
    case pdf
    case video
    case audio
    case document
    case archive
    case text
    case folder
    case application

    /// The kind of a file of `type` (a type identifier), or `nil` when it is none of these. The order matters: a PDF
    /// is also "composite content", a Word document is also a ZIP archive, rich text is also text, and an app is
    /// also a folder.
    public init?(of type: String?, isDirectory: Bool) {
        let type = type.flatMap(UTType.init)
        if let type, type.conforms(to: .application) || type.conforms(to: .applicationBundle) {
            self = .application
            return
        }
        if isDirectory, !(type?.conforms(to: .package) ?? false) {
            self = .folder
            return
        }
        guard let type else { return nil }
        let documents: [UTType] = [.presentation, .spreadsheet, .rtf, .rtfd, .flatRTFD]
        let documentIdentifiers = [
            "org.openxmlformats.openxml", "com.microsoft.word.doc", "org.oasis-open.opendocument.text",
            "com.apple.iwork.pages.sffpages", "com.apple.iwork.pages.pages",
        ]
        if type.conforms(to: .pdf) {
            self = .pdf
        } else if type.conforms(to: .image) {
            self = .picture
        } else if type.conforms(to: .movie) || type.conforms(to: .video) {
            self = .video
        } else if type.conforms(to: .audio) {
            self = .audio
        } else if documents.contains(where: type.conforms(to:))
            || documentIdentifiers.compactMap(UTType.init).contains(where: type.conforms(to:))
        {
            self = .document
        } else if type.conforms(to: .archive) {
            self = .archive
        } else if type.conforms(to: .text) {
            self = .text
        } else {
            return nil
        }
    }
}

/// One test a new file is put to.
public enum WatchCriterion: Codable, Equatable, Hashable, Sendable {
    case name(TextTest, String)
    /// One or more extensions, separated by commas or spaces; empty for a file without one.
    case fileExtension(is: Bool, String)
    case kind(is: Bool, FileKind)
    case size(larger: Bool, bytes: Int64)
    case screenshot(Bool)

    /// What a criterion tests, for choosing one in Settings.
    public enum Field: String, CaseIterable, Sendable {
        case name
        case fileExtension
        case kind
        case size
        case screenshot
    }

    public var field: Field {
        switch self {
        case .name: .name
        case .fileExtension: .fileExtension
        case .kind: .kind
        case .size: .size
        case .screenshot: .screenshot
        }
    }

    /// A criterion of `field` to edit from: one that, before anything is typed into it, takes everything it can.
    public static func starting(_ field: Field) -> WatchCriterion {
        switch field {
        case .name: .name(.contains, "")
        case .fileExtension: .fileExtension(is: true, "pdf")
        case .kind: .kind(is: true, .picture)
        case .size: .size(larger: true, bytes: 10_000_000)
        case .screenshot: .screenshot(true)
        }
    }

    public func matches(_ file: WatchedFile) -> Bool {
        switch self {
        case .name(let test, let text):
            let text = text.trimmingCharacters(in: .whitespaces).lowercased()
            // A test with nothing in it yet takes everything, rather than stop the folder taking anything.
            guard !text.isEmpty else { return true }
            let name = file.name.lowercased()
            switch test {
            case .equals: return name == text
            case .notEquals: return name != text
            case .contains: return name.contains(text)
            case .notContains: return !name.contains(text)
            case .beginsWith: return name.hasPrefix(text)
            case .endsWith: return name.hasSuffix(text)
            }
        case .fileExtension(let isOne, let list):
            let wanted = Self.extensions(in: list)
            let has = wanted.isEmpty ? file.fileExtension.isEmpty : wanted.contains(file.fileExtension)
            return has == isOne
        case .kind(let isOne, let kind):
            return (FileKind(of: file.contentType, isDirectory: file.isDirectory) == kind) == isOne
        case .size(let larger, let bytes):
            guard let size = file.size else { return false }
            return larger ? size > bytes : size < bytes
        case .screenshot(let isOne):
            return file.isScreenshot == isOne
        }
    }

    /// The extensions in `list`, lowercased, without dots.
    static func extensions(in list: String) -> Set<String> {
        Set(
            list.lowercased().split(whereSeparator: { $0 == "," || $0.isWhitespace })
                .map { $0.drop(while: { $0 == "." }) }.filter { !$0.isEmpty }.map(String.init))
    }
}

/// What a criterion is tested against: a file's facts, read once it has settled.
public struct WatchedFile: Equatable, Sendable {
    public var name: String
    public var isDirectory: Bool
    /// `nil` for a folder.
    public var size: Int64?
    /// Its type identifier, when the system knows it.
    public var contentType: String?
    public var isScreenshot: Bool

    public init(name: String, isDirectory: Bool, size: Int64?, contentType: String?, isScreenshot: Bool) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.contentType = contentType
        self.isScreenshot = isScreenshot
    }

    public var fileExtension: String { (name as NSString).pathExtension.lowercased() }

    /// The Spotlight attribute macOS writes on every screenshot it saves: `true`, as a property list.
    static let screenshotAttribute = "com.apple.metadata:kMDItemIsScreenCapture"

    /// The facts of the file at `url`, or `nil` when it isn't there. Reads the disk: off the main thread
    /// (`BlockingIO`).
    public static func read(_ url: URL) -> WatchedFile? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentTypeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        let isDirectory = values.isDirectory ?? false
        return WatchedFile(
            name: url.lastPathComponent, isDirectory: isDirectory,
            size: isDirectory ? nil : values.fileSize.map(Int64.init),
            contentType: values.contentType?.identifier, isScreenshot: isScreenshot(url))
    }

    private static func isScreenshot(_ url: URL) -> Bool {
        let length = getxattr(url.path, screenshotAttribute, nil, 0, 0, 0)
        guard length > 0, length < 1024 else { return false }
        var bytes = [UInt8](repeating: 0, count: length)
        guard getxattr(url.path, screenshotAttribute, &bytes, length, 0, 0) == length else { return false }
        let value = try? PropertyListSerialization.propertyList(from: Data(bytes), options: [], format: nil)
        return (value as? Bool) ?? ((value as? NSNumber)?.boolValue ?? false)
    }
}
