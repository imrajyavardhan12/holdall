import Carbon.HIToolbox
import Foundation

/// Registers global shortcuts with the system and reports when one is pressed (ADR 0011).
///
/// Uses the Carbon hot key API, which needs no permission: the system delivers only the registered key combinations,
/// so nothing else typed is seen (unlike an event tap or a global key monitor, which need Accessibility or Input
/// Monitoring, ADR 0003).
@MainActor
public final class HotKeyCenter {
    /// Called on the main thread when a registered shortcut is pressed.
    public var onPress: ((ShortcutAction) -> Void)?

    /// The shortcuts registered now.
    public private(set) var registered: [ShortcutAction: KeyboardShortcut] = [:]
    /// The actions whose shortcut the last `register` couldn't register.
    public private(set) var refused: Set<ShortcutAction> = []

    private(set) var references: [ShortcutAction: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    /// Tells this center's shortcuts from another's in the shared event stream.
    let signature: OSType
    private static var nextSignature: OSType = 0x484C_4400  // "HLD" and a counter

    public init() {
        Self.nextSignature += 1
        signature = Self.nextSignature
    }

    /// Makes these the registered shortcuts. One held already for the same action is kept as it is, never let go
    /// even for a moment (another app could take it in between); one that changed or is left out is let go, and
    /// the rest are registered, retrying any refused before.
    /// - Returns: The actions whose shortcut couldn't be registered: taken already (by another app, or another
    ///   action), or one the system wouldn't deliver (`KeyboardShortcut.isRegistrable`).
    @discardableResult
    public func register(_ shortcuts: [ShortcutAction: KeyboardShortcut]) -> Set<ShortcutAction> {
        for (action, reference) in references where shortcuts[action] != registered[action] {
            UnregisterEventHotKey(reference)
            references[action] = nil
            registered[action] = nil
        }
        installHandlerIfNeeded()
        var refused: Set<ShortcutAction> = []
        for (action, shortcut) in shortcuts.sorted(by: { $0.key.index < $1.key.index })
        where registered[action] != shortcut {
            guard shortcut.isRegistrable else {
                refused.insert(action)
                continue
            }
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(shortcut.keyCode), shortcut.carbonModifiers,
                EventHotKeyID(signature: signature, id: action.index),
                GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference)
            if status == noErr, let reference {
                references[action] = reference
                registered[action] = shortcut
            } else {
                refused.insert(action)
            }
        }
        self.refused = refused
        return refused
    }

    public func unregisterAll() {
        for reference in references.values {
            UnregisterEventHotKey(reference)
        }
        references.removeAll()
        registered.removeAll()
        refused.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard status == noErr else { return status }
                let center = Unmanaged<HotKeyCenter>.fromOpaque(context).takeUnretainedValue()
                // Carbon delivers hot key events on the main thread, from the main run loop.
                return MainActor.assumeIsolated { center.pressed(id) ? noErr : OSStatus(eventNotHandledErr) }
            }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    /// Handles a hot key event if it is one of this center's.
    private func pressed(_ id: EventHotKeyID) -> Bool {
        guard id.signature == signature, let action = ShortcutAction.allCases.first(where: { $0.index == id.id })
        else { return false }
        onPress?(action)
        return true
    }

    isolated deinit {
        unregisterAll()
        if let handler {
            RemoveEventHandler(handler)
        }
    }
}

extension ShortcutAction {
    /// A stable number for the action, as hot key events identify it.
    var index: UInt32 {
        UInt32(Self.allCases.firstIndex(of: self) ?? 0) + 1
    }
}
