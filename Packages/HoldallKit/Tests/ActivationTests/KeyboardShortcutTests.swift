import Carbon.HIToolbox
import Foundation
import Testing

@testable import Activation

@Suite("KeyboardShortcut")
struct KeyboardShortcutTests {
    @Test func defaultsReadAsTheyArePressed() {
        let shown = ShortcutAction.allCases.map { $0.defaultShortcut.displayString }
        #expect(shown == ["⌃⌥⌘N", "⌃⌥⌘V", "⌃⌥⌘R", "⌃⌥⌘W"])
    }

    @Test func defaultsAreDistinctAndRegistrable() {
        let shortcuts = ShortcutAction.allCases.map(\.defaultShortcut)
        #expect(Set(shortcuts).count == shortcuts.count)
        #expect(shortcuts.allSatisfy { $0.isRegistrable })
    }

    @Test func aGlobalShortcutNeedsCommandOrControl() {
        // Since macOS 15, Option alone or with Shift no longer registers; Shift alone or no modifier would take
        // ordinary typing.
        let n = KeyboardShortcut.KeyCode.n
        #expect(KeyboardShortcut(keyCode: n, modifiers: [.command]).isRegistrable)
        #expect(KeyboardShortcut(keyCode: n, modifiers: [.control]).isRegistrable)
        #expect(KeyboardShortcut(keyCode: n, modifiers: [.control, .option]).isRegistrable)
        #expect(!KeyboardShortcut(keyCode: n, modifiers: [.option]).isRegistrable)
        #expect(!KeyboardShortcut(keyCode: n, modifiers: [.option, .shift]).isRegistrable)
        #expect(!KeyboardShortcut(keyCode: n, modifiers: [.shift]).isRegistrable)
        #expect(!KeyboardShortcut(keyCode: n, modifiers: []).isRegistrable)
    }

    @Test func modifiersReadInTheUsualOrder() {
        let shortcut = KeyboardShortcut(
            keyCode: KeyboardShortcut.KeyCode.n, modifiers: [.command, .shift, .option, .control])
        #expect(shortcut.displayString == "⌃⌥⇧⌘N")
    }

    @Test func menusGetTheKeyAndModifiers() {
        let shortcut = ShortcutAction.newShelf.defaultShortcut
        #expect(shortcut.keyEquivalent == "n")
        #expect(shortcut.modifiers == [.control, .option, .command])
    }

    @Test func carbonModifierBits() {
        #expect(ShortcutAction.newShelf.defaultShortcut.carbonModifiers == 0x1000 | 0x0800 | 0x0100)
        #expect(KeyboardShortcut(keyCode: 0, modifiers: [.shift]).carbonModifiers == 0x0200)
    }

    @Test func aShortcutSurvivesEncoding() throws {
        let shortcut = ShortcutAction.closeAllShelves.defaultShortcut
        let decoded = try JSONDecoder().decode(KeyboardShortcut.self, from: JSONEncoder().encode(shortcut))
        #expect(decoded == shortcut)
    }
}

@MainActor
@Suite("HotKeyCenter")
struct HotKeyCenterTests {
    /// Combinations nobody uses, so the tests never collide with a running Holdall or another app.
    let first = KeyboardShortcut(keyCode: 0x6F, modifiers: [.control, .option, .shift, .command])  // F12
    let second = KeyboardShortcut(keyCode: 0x67, modifiers: [.control, .option, .shift, .command])  // F11

    @Test func registersShortcutsAndLetsThemGo() {
        let center = HotKeyCenter()
        let refused = center.register([.newShelf: first, .closeAllShelves: second])
        #expect(refused.isEmpty)
        #expect(center.registered == [.newShelf: first, .closeAllShelves: second])
        center.unregisterAll()
        #expect(center.registered.isEmpty)
        // Free again for anyone.
        let other = HotKeyCenter()
        #expect(other.register([.newShelf: first]).isEmpty)
        other.unregisterAll()
    }

    @Test func aShortcutTakenAlreadyIsReported() {
        let holder = HotKeyCenter()
        #expect(holder.register([.newShelf: first]).isEmpty)
        let center = HotKeyCenter()
        #expect(center.register([.reopenLastShelf: first]) == [.reopenLastShelf])
        #expect(center.refused == [.reopenLastShelf])
        holder.unregisterAll()
        center.unregisterAll()
    }

    @Test func aShortcutTheSystemWontDeliverIsRefused() {
        let optionOnly = KeyboardShortcut(keyCode: KeyboardShortcut.KeyCode.n, modifiers: [.option])
        let center = HotKeyCenter()
        #expect(center.register([.newShelf: optionOnly]) == [.newShelf])
        center.unregisterAll()
    }

    @Test func aPressReachesTheActionItsShortcutIsFor() {
        let center = HotKeyCenter()
        var pressed: [ShortcutAction] = []
        center.onPress = { pressed.append($0) }
        center.register([.newShelf: first, .closeAllShelves: second])
        // The event the system sends when a registered shortcut is pressed.
        #expect(send(EventHotKeyID(signature: center.signature, id: ShortcutAction.closeAllShelves.index)) == noErr)
        #expect(pressed == [.closeAllShelves])
        // Another app's (or another center's) shortcut isn't this center's to handle.
        #expect(send(EventHotKeyID(signature: center.signature + 1, id: ShortcutAction.newShelf.index)) != noErr)
        #expect(pressed == [.closeAllShelves])
        center.unregisterAll()
    }

    private func send(_ id: EventHotKeyID) -> OSStatus {
        var event: EventRef?
        CreateEvent(
            nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, EventAttributes(kEventAttributeNone),
            &event)
        guard let event else { return OSStatus(eventInternalErr) }
        defer { ReleaseEvent(event) }
        var id = id
        SetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            MemoryLayout<EventHotKeyID>.size, &id)
        return SendEventToEventTarget(event, GetApplicationEventTarget())
    }

    @Test func registeringAgainKeepsTheShortcutsAlreadyHeld() {
        // Another app holds one shortcut; registering the same set again (any settings change) must not let go of
        // the others, even for a moment: another app could take them in between.
        let holder = HotKeyCenter()
        holder.register([.newShelf: first])
        let center = HotKeyCenter()
        center.register([.newShelf: first, .closeAllShelves: second])
        let held = center.references[.closeAllShelves]
        #expect(center.register([.newShelf: first, .closeAllShelves: second]) == [.newShelf])
        #expect(center.references[.closeAllShelves] == held)
        // Once free, the refused one is taken on the next try, and the held one still isn't touched.
        holder.unregisterAll()
        #expect(center.register([.newShelf: first, .closeAllShelves: second]).isEmpty)
        #expect(center.registered == [.newShelf: first, .closeAllShelves: second])
        #expect(center.references[.closeAllShelves] == held)
        center.unregisterAll()
    }

    @Test func anActionLeftOutIsLetGo() {
        let center = HotKeyCenter()
        center.register([.newShelf: first, .closeAllShelves: second])
        center.register([.newShelf: first])
        #expect(center.registered == [.newShelf: first])
        let other = HotKeyCenter()
        #expect(other.register([.closeAllShelves: second]).isEmpty)
        other.unregisterAll()
        center.unregisterAll()
    }

    @Test func registeringAgainReplacesTheEarlierShortcuts() {
        let center = HotKeyCenter()
        center.register([.newShelf: first])
        center.register([.newShelf: second])
        #expect(center.registered == [.newShelf: second])
        // The first is free again.
        let other = HotKeyCenter()
        #expect(other.register([.newShelf: first]).isEmpty)
        other.unregisterAll()
        center.unregisterAll()
    }
}
