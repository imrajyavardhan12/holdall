import Foundation

/// A key pressed with modifiers, used as a global shortcut (ADR 0011).
public struct KeyboardShortcut: Hashable, Codable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Codable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)

        /// As menus show them: ⌃⌥⇧⌘, in that order.
        public var displayString: String {
            var shown = ""
            if contains(.control) { shown += "⌃" }
            if contains(.option) { shown += "⌥" }
            if contains(.shift) { shown += "⇧" }
            if contains(.command) { shown += "⌘" }
            return shown
        }
    }

    /// Virtual key codes of the keys Holdall's shortcuts use: the key's place on the keyboard, whatever its layout.
    public enum KeyCode {
        public static let n: UInt16 = 0x2D
        public static let r: UInt16 = 0x0F
        public static let v: UInt16 = 0x09
        public static let w: UInt16 = 0x0D
    }

    public let keyCode: UInt16
    public let modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Whether macOS delivers it as a global shortcut without taking ordinary typing: it needs ⌘ or ⌃. Since
    /// macOS 15, a shortcut with only ⌥, or ⌥⇧, isn't delivered at all.
    public var isRegistrable: Bool {
        !modifiers.isDisjoint(with: [.command, .control])
    }

    /// As menus show it: ⌃⌥⇧⌘ in that order, then the key.
    public var displayString: String {
        modifiers.displayString + (Self.keys[keyCode]?.name ?? "#\(keyCode)")
    }

    /// The key as a menu item's key equivalent: lowercase, the modifiers given separately. Empty for a key without a
    /// name here.
    public var keyEquivalent: String {
        Self.keys[keyCode]?.equivalent ?? ""
    }

    /// Whether the key has a name here, so it can be shown and chosen. Escape (which cancels recording), Tab and the
    /// keypad keys don't.
    public var isRecordable: Bool {
        Self.keys[keyCode] != nil
    }

    /// Whether it leaves apps their own shortcuts. A key that types or edits text (a letter, Space, an arrow) needs
    /// two of ⌃ ⌥ ⌘: with ⌘ or ⌃ alone, or with ⇧ added, it is a shortcut apps use in their menus and text fields
    /// (⌘C, ⇧⌘N, ⌃A), and holding it globally would take it from every app. A function key needs only one.
    public var leavesAppShortcutsAlone: Bool {
        Self.keys[keyCode]?.isFunctionKey == true
            || modifiers.intersection([.control, .option, .command]).rawValue.nonzeroBitCount >= 2
    }

    /// The modifier bits `RegisterEventHotKey` takes (`cmdKey`, `shiftKey`, `optionKey`, `controlKey` in Carbon).
    var carbonModifiers: UInt32 {
        var bits: UInt32 = 0
        if modifiers.contains(.command) { bits |= 0x0100 }
        if modifiers.contains(.shift) { bits |= 0x0200 }
        if modifiers.contains(.option) { bits |= 0x0800 }
        if modifiers.contains(.control) { bits |= 0x1000 }
        return bits
    }

    /// A key Holdall can show: its name as the key reads on a US keyboard (ADR 0011), and its menu key equivalent.
    private struct Key: Sendable {
        let name: String
        let equivalent: String
        var isFunctionKey = false
    }

    /// The keys a shortcut can use, by virtual key code.
    private static let keys: [UInt16: Key] = {
        var keys: [UInt16: Key] = [:]
        let typed: [UInt16: String] = [
            0x00: "a", 0x0B: "b", 0x08: "c", 0x02: "d", 0x0E: "e", 0x03: "f", 0x05: "g", 0x04: "h", 0x22: "i",
            0x26: "j", 0x28: "k", 0x25: "l", 0x2E: "m", 0x2D: "n", 0x1F: "o", 0x23: "p", 0x0C: "q", 0x0F: "r",
            0x01: "s", 0x11: "t", 0x20: "u", 0x09: "v", 0x0D: "w", 0x07: "x", 0x10: "y", 0x06: "z", 0x1D: "0",
            0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9",
            0x1B: "-", 0x18: "=", 0x21: "[", 0x1E: "]", 0x2A: "\\", 0x29: ";", 0x27: "'", 0x2B: ",", 0x2F: ".",
            0x2C: "/", 0x32: "`",
        ]
        for (code, character) in typed {
            keys[code] = Key(name: character.uppercased(), equivalent: character)
        }
        // Menus take these as the characters AppKit names `NSUpArrowFunctionKey` (U+F700) and so on.
        let special: [UInt16: (String, UInt32)] = [
            0x31: ("Space", 0x20), 0x24: ("↩", 0x0D), 0x33: ("⌫", 0x08), 0x75: ("⌦", 0xF728), 0x7E: ("↑", 0xF700),
            0x7D: ("↓", 0xF701), 0x7B: ("←", 0xF702), 0x7C: ("→", 0xF703), 0x73: ("↖", 0xF729), 0x77: ("↘", 0xF72B),
            0x74: ("⇞", 0xF72C), 0x79: ("⇟", 0xF72D),
        ]
        for (code, (name, character)) in special {
            keys[code] = Key(name: name, equivalent: Self.character(character))
        }
        let functionKeys: [UInt16] = [
            0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F, 0x69, 0x6B, 0x71, 0x6A, 0x40,
            0x4F, 0x50, 0x5A,
        ]
        for (index, code) in functionKeys.enumerated() {
            keys[code] = Key(
                name: "F\(index + 1)", equivalent: Self.character(0xF704 + UInt32(index)), isFunctionKey: true)
        }
        return keys
    }()

    private static func character(_ scalar: UInt32) -> String {
        Unicode.Scalar(scalar).map { String(Character($0)) } ?? ""
    }
}

/// What a global shortcut does.
public enum ShortcutAction: String, CaseIterable, Sendable {
    case newShelf
    case newShelfFromClipboard
    case reopenLastShelf
    case closeAllShelves

    /// ⌃⌥⌘ and a letter: three modifiers keep clear of the shortcuts apps and the system already use.
    public var defaultShortcut: KeyboardShortcut {
        let key: UInt16 =
            switch self {
            case .newShelf: KeyboardShortcut.KeyCode.n
            case .newShelfFromClipboard: KeyboardShortcut.KeyCode.v
            case .reopenLastShelf: KeyboardShortcut.KeyCode.r
            case .closeAllShelves: KeyboardShortcut.KeyCode.w
            }
        return KeyboardShortcut(keyCode: key, modifiers: [.control, .option, .command])
    }
}
