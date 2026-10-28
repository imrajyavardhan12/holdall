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
        var shown = ""
        if modifiers.contains(.control) { shown += "⌃" }
        if modifiers.contains(.option) { shown += "⌥" }
        if modifiers.contains(.shift) { shown += "⇧" }
        if modifiers.contains(.command) { shown += "⌘" }
        return shown + (Self.keyNames[keyCode]?.uppercased() ?? "#\(keyCode)")
    }

    /// The key as a menu item's key equivalent: lowercase, the modifiers given separately. Empty for a key without a
    /// name here.
    public var keyEquivalent: String {
        Self.keyNames[keyCode] ?? ""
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

    /// Letters and digits by virtual key code, as they read on a US keyboard.
    private static let keyNames: [UInt16: String] = [
        0x00: "a", 0x0B: "b", 0x08: "c", 0x02: "d", 0x0E: "e", 0x03: "f", 0x05: "g", 0x04: "h", 0x22: "i", 0x26: "j",
        0x28: "k", 0x25: "l", 0x2E: "m", 0x2D: "n", 0x1F: "o", 0x23: "p", 0x0C: "q", 0x0F: "r", 0x01: "s", 0x11: "t",
        0x20: "u", 0x09: "v", 0x0D: "w", 0x07: "x", 0x10: "y", 0x06: "z", 0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3",
        0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9",
    ]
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
