import Foundation

/// Apps that never open a shelf: dragging from one of them, neither a shake nor a held key opens a shelf (ADR 0013).
public struct IgnoredApps: VersionedSetting, Equatable {
    /// Where `UserDefaults` keeps them.
    public static let defaultsKey = "ignoredApps"

    public struct App: Codable, Hashable, Sendable {
        public let bundleID: String
        /// As the app was named when added, for the list in Settings.
        public let name: String

        public init(bundleID: String, name: String) {
            self.bundleID = bundleID
            self.name = name
        }
    }

    /// By name.
    public private(set) var apps: [App] = []

    public init() {}

    /// Whether the app with this bundle ID is ignored. Bundle IDs are compared without case, as Launch Services
    /// does; an app without one (a bare tool) is never ignored.
    public func contains(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return apps.contains { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    /// Adds an app, or renames it if it is listed already.
    public mutating func add(_ app: App) {
        remove(bundleID: app.bundleID)
        apps.append(app)
        apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public mutating func remove(bundleID: String) {
        apps.removeAll { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    // MARK: Saved format

    /// The version `encoded()` writes. Bump it for any change to the format, and read the earlier ones.
    public static let formatVersion = 1

    public enum FormatError: Error, Equatable {
        case unsupportedVersion(Int)
    }

    /// `{"version": 1, "apps": [{"bundleID": …, "name": …}]}`
    private struct Stored: Codable {
        var version: Int
        var apps: [App]
    }

    private struct Header: Decodable {
        var version: Int
    }

    public init(data: Data) throws {
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).version
        guard version == Self.formatVersion else { throw FormatError.unsupportedVersion(version) }
        for app in try decoder.decode(Stored.self, from: data).apps {
            add(app)
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Stored(version: Self.formatVersion, apps: apps))
    }
}
