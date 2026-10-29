import Foundation
import Testing

@testable import Activation

@Suite("ShortcutBindings")
struct ShortcutBindingsTests {
    let j = KeyboardShortcut(keyCode: 0x26, modifiers: [.control, .option, .command])
    let k = KeyboardShortcut(keyCode: 0x28, modifiers: [.control, .option])

    @Test func eachActionStartsWithItsDefault() {
        let bindings = ShortcutBindings()
        for action in ShortcutAction.allCases {
            #expect(bindings[action] == action.defaultShortcut)
        }
        #expect(bindings.isDefault)
        #expect(bindings.active.count == ShortcutAction.allCases.count)
    }

    @Test func aShortcutCanBeChangedOrCleared() {
        var bindings = ShortcutBindings()
        bindings[.newShelf] = j
        bindings[.closeAllShelves] = nil
        #expect(bindings[.newShelf] == j)
        #expect(bindings[.closeAllShelves] == nil)
        #expect(!bindings.isDefault)
        #expect(bindings.active[.closeAllShelves] == nil)
        #expect(bindings.active[.newShelf] == j)
        #expect(bindings.active.count == ShortcutAction.allCases.count - 1)
    }

    @Test func choosingTheDefaultAgainIsTheDefault() {
        var bindings = ShortcutBindings()
        bindings[.newShelf] = j
        bindings[.newShelf] = ShortcutAction.newShelf.defaultShortcut
        #expect(bindings.isDefault)
        #expect(bindings == ShortcutBindings())
    }

    @Test func restoringDefaultsUndoesEveryChoice() {
        var bindings = ShortcutBindings()
        bindings[.newShelf] = j
        bindings[.reopenLastShelf] = nil
        bindings.restoreDefaults()
        #expect(bindings == ShortcutBindings())
    }

    // MARK: Recording rules

    @Test func aKeyWithoutANameCantBeRecorded() {
        let escape = KeyboardShortcut(keyCode: 0x35, modifiers: [.control, .option, .command])
        let tab = KeyboardShortcut(keyCode: 0x30, modifiers: [.control, .option, .command])
        #expect(ShortcutBindings().problem(with: escape, for: .newShelf) == .unsupportedKey)
        #expect(ShortcutBindings().problem(with: tab, for: .newShelf) == .unsupportedKey)
    }

    @Test func aShortcutNeedsCommandOrControl() {
        let optionShift = KeyboardShortcut(keyCode: 0x26, modifiers: [.option, .shift])
        let plain = KeyboardShortcut(keyCode: 0x26, modifiers: [])
        #expect(ShortcutBindings().problem(with: optionShift, for: .newShelf) == .needsCommandOrControl)
        #expect(ShortcutBindings().problem(with: plain, for: .newShelf) == .needsCommandOrControl)
    }

    @Test func aTypingKeyNeedsTwoOfControlOptionCommand() {
        // With ⌘ or ⌃ alone (Shift doesn't count) it is a shortcut apps use: ⌘C, ⇧⌘N, ⌃A in text fields,
        // ⌘Space, ⌘←.
        let bindings = ShortcutBindings()
        for (key, modifiers): (UInt16, KeyboardShortcut.Modifiers) in [
            (0x08, [.command]), (0x2D, [.command, .shift]), (0x00, [.control]), (0x31, [.command]),
            (0x7B, [.command]), (0x12, [.control, .shift]),
        ] {
            let shortcut = KeyboardShortcut(keyCode: key, modifiers: modifiers)
            #expect(bindings.problem(with: shortcut, for: .newShelf) == .needsAnotherModifier)
        }
        #expect(
            bindings.problem(with: KeyboardShortcut(keyCode: 0x08, modifiers: [.command, .option]), for: .newShelf)
                == nil)
        #expect(bindings.problem(with: k, for: .newShelf) == nil)
        #expect(
            bindings.problem(with: KeyboardShortcut(keyCode: 0x31, modifiers: [.control, .option]), for: .newShelf)
                == nil)
    }

    @Test func aFunctionKeyNeedsOnlyCommandOrControl() {
        let f5 = KeyboardShortcut(keyCode: 0x60, modifiers: [.command])
        #expect(ShortcutBindings().problem(with: f5, for: .newShelf) == nil)
        #expect(
            ShortcutBindings().problem(with: KeyboardShortcut(keyCode: 0x60, modifiers: []), for: .newShelf)
                == .needsCommandOrControl)
    }

    @Test func aShortcutAnotherActionHasIsRefused() {
        var bindings = ShortcutBindings()
        let newShelf = ShortcutAction.newShelf.defaultShortcut
        #expect(bindings.problem(with: newShelf, for: .closeAllShelves) == .usedBy(.newShelf))
        // Its own shortcut, recorded again, is fine.
        #expect(bindings.problem(with: newShelf, for: .newShelf) == nil)
        // Once the other action lets it go, it is free.
        bindings[.newShelf] = nil
        #expect(bindings.problem(with: newShelf, for: .closeAllShelves) == nil)
        bindings[.reopenLastShelf] = j
        #expect(bindings.problem(with: j, for: .newShelf) == .usedBy(.reopenLastShelf))
    }

    // MARK: Saved format

    @Test func choicesSurviveSaving() throws {
        var bindings = ShortcutBindings()
        bindings[.newShelf] = j
        bindings[.closeAllShelves] = nil
        let decoded = try ShortcutBindings(data: bindings.encoded())
        #expect(decoded == bindings)
        #expect(decoded[.newShelf] == j)
        #expect(decoded[.closeAllShelves] == nil)
        #expect(decoded[.reopenLastShelf] == ShortcutAction.reopenLastShelf.defaultShortcut)
    }

    /// The saved format, as written: changing it needs a new version, and a way to read this one.
    @Test func readsVersionOne() throws {
        let saved =
            #"{"cleared":["closeAllShelves"],"shortcuts":{"newShelf":{"keyCode":38,"modifiers":11}},"version":1}"#
        let bindings = try ShortcutBindings(data: Data(saved.utf8))
        #expect(bindings[.newShelf] == j)
        #expect(bindings[.closeAllShelves] == nil)
        #expect(try String(decoding: bindings.encoded(), as: UTF8.self) == saved)
    }

    @Test func aLaterVersionIsNotRead() {
        let saved = #"{"version":2,"bindings":[]}"#
        #expect(throws: ShortcutBindings.FormatError.unsupportedVersion(2)) {
            try ShortcutBindings(data: Data(saved.utf8))
        }
    }

    @Test func damagedDataIsNotRead() {
        #expect(throws: (any Error).self) { try ShortcutBindings(data: Data("{\"version\":1".utf8)) }
        #expect(throws: (any Error).self) { try ShortcutBindings(data: Data()) }
    }

    @Test func choicesForActionsALaterVersionAddedAreKept() throws {
        // A later version saved a shortcut for an action this one doesn't know: it isn't used, but saving again
        // (after another change) keeps it.
        let saved =
            #"{"cleared":["pasteAsPlainText"],"shortcuts":{"openSettings":{"keyCode":38,"modifiers":11}},"version":1}"#
        var bindings = try ShortcutBindings(data: Data(saved.utf8))
        #expect(bindings.active.count == ShortcutAction.allCases.count)
        #expect(bindings.problem(with: j, for: .newShelf) == nil)
        bindings[.newShelf] = k
        let again = try String(decoding: bindings.encoded(), as: UTF8.self)
        #expect(again.contains(#""openSettings":{"keyCode":38,"modifiers":11}"#))
        #expect(again.contains(#""pasteAsPlainText""#))
        // Restoring defaults restores this version's actions; the later version's choices are not shown here, so
        // they stay.
        bindings.restoreDefaults()
        #expect(bindings.isDefault)
        #expect(try String(decoding: bindings.encoded(), as: UTF8.self) == saved)
    }
}

@Suite("KeyboardShortcut keys")
struct KeyboardShortcutKeyTests {
    @Test func specialKeysReadAsMenusShowThem() {
        let shown = [
            (0x60, "F5"), (0x6F, "F12"), (0x5A, "F20"), (0x31, "Space"), (0x24, "↩"), (0x33, "⌫"),
            (0x7B, "←"), (0x7E, "↑"), (0x2B, ","), (0x2C, "/"), (0x32, "`"), (0x00, "A"), (0x1D, "0"),
        ]
        for (key, name) in shown {
            #expect(KeyboardShortcut(keyCode: UInt16(key), modifiers: [.command]).displayString == "⌘" + name)
        }
    }

    @Test func specialKeysHaveMenuKeyEquivalents() {
        // Function and arrow keys are private-use characters in menus (`NSF5FunctionKey`, `NSLeftArrowFunctionKey`).
        #expect(KeyboardShortcut(keyCode: 0x60, modifiers: []).keyEquivalent == "\u{F708}")
        #expect(KeyboardShortcut(keyCode: 0x7A, modifiers: []).keyEquivalent == "\u{F704}")
        #expect(KeyboardShortcut(keyCode: 0x7B, modifiers: []).keyEquivalent == "\u{F702}")
        #expect(KeyboardShortcut(keyCode: 0x31, modifiers: []).keyEquivalent == " ")
        #expect(KeyboardShortcut(keyCode: 0x2B, modifiers: []).keyEquivalent == ",")
        #expect(KeyboardShortcut(keyCode: 0x35, modifiers: []).keyEquivalent == "")
    }
}

@Suite("SettingStore")
struct SettingStoreTests {
    /// `UserDefaults` in memory.
    final class Values: KeyValueStore {
        var values: [String: Any] = [:]
        func object(forKey key: String) -> Any? { values[key] }
        func set(_ value: Any?, forKey key: String) { values[key] = value }
    }

    let j = KeyboardShortcut(keyCode: 0x26, modifiers: [.control, .option, .command])

    @Test func nothingSavedGivesTheDefaults() {
        let store = SettingStore<ShortcutBindings>(values: Values(), key: ShortcutBindings.defaultsKey)
        #expect(store.value == ShortcutBindings())
        #expect(!store.wasUnreadable)
    }

    @Test func savedBindingsAreReadBack() throws {
        let values = Values()
        var bindings = ShortcutBindings()
        bindings[.newShelf] = j
        try SettingStore<ShortcutBindings>(values: values, key: ShortcutBindings.defaultsKey).save(bindings)
        let again = SettingStore<ShortcutBindings>(values: values, key: ShortcutBindings.defaultsKey)
        #expect(again.value == bindings)
        #expect(!again.wasUnreadable)
        #expect(values.values[ShortcutBindings.defaultsKey + ".unreadable"] == nil)
    }

    /// What may be saved under the key that this version can't read.
    enum Unreadable: CaseIterable, Sendable {
        case laterVersion, damaged, dictionary, string

        var value: Any {
            switch self {
            case .laterVersion: Data("{\"version\":2}".utf8)
            case .damaged: Data("damaged".utf8)
            case .dictionary: ["version": 2]
            case .string: "text"
            }
        }
    }

    @Test(arguments: Unreadable.allCases)
    func whatCantBeReadIsSetAsideBeforeSaving(unreadable: Unreadable) throws {
        // Data of a later version, damaged data, or a value that isn't data at all.
        let saved = unreadable.value
        let values = Values()
        values.values[ShortcutBindings.defaultsKey] = saved
        let store = SettingStore<ShortcutBindings>(values: values, key: ShortcutBindings.defaultsKey)
        #expect(store.wasUnreadable)
        #expect(store.value == ShortcutBindings())
        var bindings = ShortcutBindings()
        bindings[.newShelf] = j
        try store.save(bindings)
        #expect(!store.wasUnreadable)
        #expect(
            String(describing: values.values[ShortcutBindings.defaultsKey + ".unreadable"] ?? "none")
                == String(describing: saved))
        #expect(SettingStore<ShortcutBindings>(values: values, key: ShortcutBindings.defaultsKey).value == bindings)
    }

    @Test func aLaterUnreadableValueReplacesAnEarlierOne() throws {
        // Switching versions back and forth: each value this version can't read is set aside before it writes.
        let values = Values()
        values.values[ShortcutBindings.defaultsKey] = Data("first".utf8)
        try SettingStore<ShortcutBindings>(values: values, key: ShortcutBindings.defaultsKey).save(ShortcutBindings())
        values.values[ShortcutBindings.defaultsKey] = Data("second".utf8)
        try SettingStore<ShortcutBindings>(values: values, key: ShortcutBindings.defaultsKey).save(ShortcutBindings())
        #expect(values.values[ShortcutBindings.defaultsKey + ".unreadable"] as? Data == Data("second".utf8))
    }
}
