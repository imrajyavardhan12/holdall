import Foundation

/// The global shortcut each action has: its default, unless the user chose another or none (ADR 0012).
public struct ShortcutBindings: VersionedSetting, Equatable {
    /// Where `UserDefaults` keeps them.
    public static let defaultsKey = "keyboardShortcuts"

    /// What the user chose for an action, where it differs from the default.
    private enum Choice: Equatable, Sendable {
        case shortcut(KeyboardShortcut)
        case cleared
    }

    private var choices: [ShortcutAction: Choice] = [:]
    /// Choices a later version saved for actions this one doesn't know: not used, but kept when saving again.
    private var otherShortcuts: [String: KeyboardShortcut] = [:]
    private var otherCleared: Set<String> = []

    public init() {}

    /// The action's shortcut, or `nil` for none. Setting its default forgets the choice.
    public subscript(action: ShortcutAction) -> KeyboardShortcut? {
        get {
            switch choices[action] {
            case .shortcut(let shortcut): shortcut
            case .cleared: nil
            case nil: action.defaultShortcut
            }
        }
        set {
            choices[action] =
                newValue == action.defaultShortcut ? nil : newValue.map(Choice.shortcut) ?? .cleared
        }
    }

    /// The actions that have a shortcut, with their shortcuts.
    public var active: [ShortcutAction: KeyboardShortcut] {
        Dictionary(
            uniqueKeysWithValues: ShortcutAction.allCases.compactMap { action in self[action].map { (action, $0) } })
    }

    /// Whether every action has its default shortcut. Choices kept for a later version's actions don't count: they
    /// aren't shown here.
    public var isDefault: Bool {
        choices.isEmpty
    }

    /// Gives every action its default shortcut again. Choices kept for a later version's actions stay: they aren't
    /// shown here, so they aren't the user's to reset from this version.
    public mutating func restoreDefaults() {
        choices.removeAll()
    }

    /// Why `shortcut` can't be `action`'s, or `nil` when it can.
    public func problem(with shortcut: KeyboardShortcut, for action: ShortcutAction) -> ShortcutProblem? {
        guard shortcut.isRecordable else { return .unsupportedKey }
        guard shortcut.isRegistrable else { return .needsCommandOrControl }
        guard shortcut.leavesAppShortcutsAlone else { return .needsAnotherModifier }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && self[$0] == shortcut }) {
            return .usedBy(other)
        }
        return nil
    }

    // MARK: Saved format

    /// The version `encoded()` writes. Bump it for any change to the format, and read the earlier ones.
    public static let formatVersion = 1

    public enum FormatError: Error, Equatable {
        case unsupportedVersion(Int)
    }

    /// `{"version": 1, "shortcuts": {action: shortcut}, "cleared": [action]}`: only the actions whose shortcut isn't
    /// the default, by name, so a later version can add actions, and change defaults the user never changed.
    private struct Stored: Codable {
        var version: Int
        var shortcuts: [String: KeyboardShortcut]
        var cleared: [String]
    }

    private struct Header: Decodable {
        var version: Int
    }

    /// Reads saved bindings.
    /// - Throws: `FormatError.unsupportedVersion` for a version this one can't read, or a decoding error for data
    ///   that isn't this format.
    public init(data: Data) throws {
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).version
        guard version == Self.formatVersion else { throw FormatError.unsupportedVersion(version) }
        let stored = try decoder.decode(Stored.self, from: data)
        for (name, shortcut) in stored.shortcuts {
            if let action = ShortcutAction(rawValue: name) {
                self[action] = shortcut
            } else {
                otherShortcuts[name] = shortcut
            }
        }
        for name in stored.cleared {
            if let action = ShortcutAction(rawValue: name) {
                self[action] = nil
            } else {
                otherCleared.insert(name)
            }
        }
    }

    public func encoded() throws -> Data {
        var stored = Stored(version: Self.formatVersion, shortcuts: otherShortcuts, cleared: Array(otherCleared))
        for (action, choice) in choices {
            switch choice {
            case .shortcut(let shortcut): stored.shortcuts[action.rawValue] = shortcut
            case .cleared: stored.cleared.append(action.rawValue)
            }
        }
        stored.cleared.sort()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(stored)
    }
}

/// Why a shortcut can't be chosen.
public enum ShortcutProblem: Equatable, Sendable {
    /// A key Holdall can't show (Escape, Tab, keypad keys).
    case unsupportedKey
    /// It has neither ⌘ nor ⌃, so it isn't delivered, or would take ordinary typing (`isRegistrable`).
    case needsCommandOrControl
    /// A key that types needs two of ⌃ ⌥ ⌘, or it would take a shortcut from every app (`leavesAppShortcutsAlone`).
    case needsAnotherModifier
    /// Another action has it.
    case usedBy(ShortcutAction)
}
