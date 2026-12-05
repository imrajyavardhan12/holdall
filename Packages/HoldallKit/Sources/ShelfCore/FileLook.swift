import Foundation

/// What a shelf shows of a file before, or instead of, its content preview: whether the list opens it as a folder,
/// whether its icon is one Holdall drew, and when it last changed, so that a preview made earlier can be shown again.
public struct FileLook: Equatable, Sendable {
    /// A folder the list opens; packages, such as apps, are files.
    public var isFolder: Bool
    public var customIcon: CustomIconKind?
    /// When its content or its attributes last changed: setting an icon changes the attributes only.
    public var changed: Date?

    public init(isFolder: Bool = false, customIcon: CustomIconKind? = nil, changed: Date? = nil) {
        self.isFolder = isFolder
        self.customIcon = customIcon
        self.changed = changed
    }

    /// Reads the look of the file at `url`; `nil` when it isn't there or can't be read. Throws
    /// `VolumeReads.Unreachable` when its volume can't be reached. Blocks while its volume doesn't answer: read it
    /// through ``VolumeReads``.
    public static func read(_ url: URL) throws -> FileLook? {
        // A URL of its own: a URL asked before may answer from values it keeps, and off the main thread nothing
        // clears them.
        let url = URL(fileURLWithPath: url.path)
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [
                .isDirectoryKey, .isPackageKey, .contentModificationDateKey, .attributeModificationDateKey,
            ])
        } catch {
            if isUnreachable(error) { throw VolumeReads.Unreachable() }
            return nil
        }
        return FileLook(
            isFolder: values.isDirectory == true && values.isPackage != true,
            customIcon: CustomIconKind.recorded(on: url),
            changed: [values.contentModificationDate, values.attributeModificationDate].compactMap { $0 }.max())
    }

    /// Whether `error` says the file's volume couldn't be reached, rather than that the file isn't there or can't be
    /// read.
    static func isUnreachable(_ error: any Error) -> Bool {
        var next: NSError? = error as NSError
        while let error = next {
            if error.domain == NSPOSIXErrorDomain, unreachableCodes.contains(Int32(error.code)) { return true }
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Network errors only: an input/output error or a stale handle is one file's trouble, and holding back its whole
    /// volume for it would leave every other file there without a picture.
    private static let unreachableCodes: Set<Int32> = [
        ETIMEDOUT, ENOTCONN, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ENETRESET, ECONNRESET, ECONNABORTED,
    ]
}
