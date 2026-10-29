import Foundation

/// Where settings are kept: `UserDefaults`, or memory in tests.
public protocol KeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: KeyValueStore {}

/// A setting saved in a versioned format of its own.
public protocol VersionedSetting: Sendable {
    /// The setting as it is before the user changes it.
    init()
    /// - Throws: For data in a version this one can't read, or not in its format at all.
    init(data: Data) throws
    func encoded() throws -> Data
}

/// Reads and saves one versioned setting (ADR 0012). A saved value this version can't read (damaged, written by a
/// later version, or not data at all) leaves the setting as it starts, and is never written over: saving first sets
/// it aside under the key with `.unreadable` added, replacing anything set aside before.
public final class SettingStore<Value: VersionedSetting> {
    private let values: KeyValueStore
    private let key: String
    public private(set) var value = Value()
    /// Whether a saved value couldn't be read, so the setting is as it starts. Cleared by saving.
    public private(set) var wasUnreadable = false
    /// Why the saved value couldn't be read.
    public private(set) var readError: (any Error)?

    public init(values: KeyValueStore, key: String) {
        self.values = values
        self.key = key
        guard let saved = values.object(forKey: key) else { return }
        do {
            guard let data = saved as? Data else { throw CocoaError(.coderReadCorrupt) }
            value = try Value(data: data)
        } catch {
            wasUnreadable = true
            readError = error
        }
    }

    public func save(_ newValue: Value) throws {
        let data = try newValue.encoded()
        if wasUnreadable, let unreadable = values.object(forKey: key) {
            values.set(unreadable, forKey: key + ".unreadable")
        }
        values.set(data, forKey: key)
        value = newValue
        wasUnreadable = false
        readError = nil
    }
}
