import Foundation

/// Where settings are kept: `UserDefaults`, or memory in tests.
public protocol KeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: KeyValueStore {}

/// Reads and saves the shortcut bindings (ADR 0012). A saved value this version can't read (damaged, written by a
/// later version, or not data at all) leaves the defaults in use, and is never written over: saving first sets it
/// aside under `unreadableKey`, replacing anything set aside before.
public final class ShortcutStore {
    public static let key = "keyboardShortcuts"
    public static let unreadableKey = "keyboardShortcuts.unreadable"

    private let values: KeyValueStore
    public private(set) var bindings = ShortcutBindings()
    /// Whether a saved value couldn't be read, so the defaults are in use. Cleared by saving.
    public private(set) var wasUnreadable = false
    /// Why the saved value couldn't be read.
    public private(set) var readError: (any Error)?

    public init(values: KeyValueStore) {
        self.values = values
        guard let saved = values.object(forKey: Self.key) else { return }
        do {
            guard let data = saved as? Data else { throw CocoaError(.coderReadCorrupt) }
            bindings = try ShortcutBindings(data: data)
        } catch {
            wasUnreadable = true
            readError = error
        }
    }

    public func save(_ newBindings: ShortcutBindings) throws {
        let data = try newBindings.encoded()
        if wasUnreadable, let unreadable = values.object(forKey: Self.key) {
            values.set(unreadable, forKey: Self.unreadableKey)
        }
        values.set(data, forKey: Self.key)
        bindings = newBindings
        wasUnreadable = false
        readError = nil
    }
}
