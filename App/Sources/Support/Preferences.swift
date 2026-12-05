import Activation
import AppKit
import Combine
import ShelfCore

/// Modifier key that opens a shelf when held during a drag.
enum TriggerModifier: String, CaseIterable {
    case none
    case shift
    case control
    case option
    case command

    var flags: NSEvent.ModifierFlags {
        switch self {
        case .none: []
        case .shift: .shift
        case .control: .control
        case .option: .option
        case .command: .command
        }
    }

    var title: String {
        switch self {
        case .none: "Off"
        case .shift: "⇧ Shift"
        case .control: "⌃ Control"
        case .option: "⌥ Option"
        case .command: "⌘ Command"
        }
    }
}

/// How a shelf's background looks.
enum ShelfAppearance: String, CaseIterable {
    /// Liquid Glass: see-through with soft refraction; lightly dimmed in Dark Mode for legibility.
    case glass
    /// Clear glass: maximum see-through, minimal frosting.
    case clear

    /// Reads stored values, mapping names from earlier builds.
    init(storedValue: String?) {
        switch storedValue {
        case "clear": self = .clear
        default: self = .glass
        }
    }

    var title: String {
        switch self {
        case .glass: "Glass"
        case .clear: "Clear"
        }
    }
}

/// How a shelf's item list arranges its items.
enum ItemListMode: String {
    case grid
    case list
}

/// Typed access to user settings stored in `UserDefaults`. Observable, for the settings window.
@MainActor
final class Preferences: ObservableObject {
    private enum Key {
        static let shakeSensitivity = "shakeSensitivity"
        static let triggerModifier = "triggerModifier"
        static let shelfAppearance = "shelfAppearance"
        static let fetchesLinkPreviews = "fetchesLinkPreviews"
        static let itemListMode = "itemListMode"
        static let itemListSort = "itemListSort"
        static let collapsesItemListOnOutsideClick = "collapsesItemListOnOutsideClick"
        static let usesKeyboardShortcuts = "usesKeyboardShortcuts"
        static let docksShelves = "docksShelves"
        static let newShelfLocation = "newShelfLocation"
        static let dropsOntoNotch = "dropsOntoNotch"
        static let acceptsLinks = "acceptsLinks"
        static let lastShelfPlace = "lastShelfPlace"
        static let hasSeenWelcome = "hasSeenWelcome"
    }

    /// Stored value for a disabled shake gesture.
    private static let shakeOff = "off"

    private let defaults: UserDefaults

    /// Called after any setting changes.
    var onChange: (() -> Void)?

    /// Read once: they are written only through `shortcutBindings`.
    private let shortcuts: SettingStore<ShortcutBindings>
    private let ignored: SettingStore<IgnoredApps>

    /// Whether saved shortcuts couldn't be read (damaged, or from a later version), so the defaults are in use.
    var shortcutsWereUnreadable: Bool { shortcuts.wasUnreadable }
    /// Whether the saved ignored apps couldn't be read, so none are ignored.
    var ignoredAppsWereUnreadable: Bool { ignored.wasUnreadable }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shortcuts = SettingStore(values: defaults, key: ShortcutBindings.defaultsKey)
        ignored = SettingStore(values: defaults, key: IgnoredApps.defaultsKey)
        if let error = shortcuts.readError {
            Log.app.error("Saved keyboard shortcuts unreadable: \(String(describing: error), privacy: .public)")
        }
        if let error = ignored.readError {
            Log.app.error("Saved ignored apps unreadable: \(String(describing: error), privacy: .public)")
        }
    }

    /// Notifies observers, then saves.
    private func set(_ value: Any?, forKey key: String) {
        objectWillChange.send()
        defaults.set(value, forKey: key)
        onChange?()
    }

    /// `nil` when the shake gesture is turned off.
    var shakeSensitivity: DragActivationMonitor.Sensitivity? {
        get {
            guard let raw = defaults.string(forKey: Key.shakeSensitivity) else { return .standard }
            return raw == Self.shakeOff ? nil : DragActivationMonitor.Sensitivity(rawValue: raw) ?? .standard
        }
        set {
            set(newValue?.rawValue ?? Self.shakeOff, forKey: Key.shakeSensitivity)
        }
    }

    var shelfAppearance: ShelfAppearance {
        get { ShelfAppearance(storedValue: defaults.string(forKey: Key.shelfAppearance)) }
        set {
            set(newValue.rawValue, forKey: Key.shelfAppearance)
        }
    }

    /// Fetch page titles and preview images for dropped links. On by default.
    var fetchesLinkPreviews: Bool {
        get { defaults.object(forKey: Key.fetchesLinkPreviews) as? Bool ?? true }
        set {
            set(newValue, forKey: Key.fetchesLinkPreviews)
        }
    }

    /// The item list's last-used arrangement, shared by all shelves. Not a menu setting, so changing it
    /// doesn't notify `onChange`.
    var itemListMode: ItemListMode {
        get { defaults.string(forKey: Key.itemListMode).flatMap(ItemListMode.init) ?? .grid }
        set { defaults.set(newValue.rawValue, forKey: Key.itemListMode) }
    }

    /// How the item list orders entries, shared across shelves.
    var itemListSort: ItemSort {
        get { defaults.string(forKey: Key.itemListSort).flatMap(ItemSort.init) ?? .added }
        set { defaults.set(newValue.rawValue, forKey: Key.itemListSort) }
    }

    /// Collapse an open item list when the user clicks anywhere outside its shelf. On by default.
    var collapsesItemListOnOutsideClick: Bool {
        get { defaults.object(forKey: Key.collapsesItemListOnOutsideClick) as? Bool ?? true }
        set {
            set(newValue, forKey: Key.collapsesItemListOnOutsideClick)
        }
    }

    /// Whether the global keyboard shortcuts work (ADR 0011). On by default.
    var usesKeyboardShortcuts: Bool {
        get { defaults.object(forKey: Key.usesKeyboardShortcuts) as? Bool ?? true }
        set {
            set(newValue, forKey: Key.usesKeyboardShortcuts)
        }
    }

    /// Whether shelves dock to the left and right screen edges (ADR 0009). On by default.
    var docksShelves: Bool {
        get { defaults.object(forKey: Key.docksShelves) as? Bool ?? true }
        set { set(newValue, forKey: Key.docksShelves) }
    }

    /// The global shortcut each action has (ADR 0012). Saved shortcuts that couldn't be read are set aside, never
    /// written over (`SettingStore`).
    var shortcutBindings: ShortcutBindings {
        get { shortcuts.value }
        set {
            objectWillChange.send()
            do {
                try shortcuts.save(newValue)
            } catch {
                Log.app.error("Keyboard shortcuts not saved: \(error.logCode, privacy: .public)")
                return
            }
            onChange?()
        }
    }

    /// Apps that never open a shelf by a drag (ADR 0013). Saved ones that couldn't be read are set aside, never
    /// written over (`SettingStore`).
    var ignoredApps: IgnoredApps {
        get { ignored.value }
        set {
            objectWillChange.send()
            do {
                try ignored.save(newValue)
            } catch {
                Log.app.error("Ignored apps not saved: \(error.logCode, privacy: .public)")
                return
            }
            onChange?()
        }
    }

    /// Whether a drop onto the notch opens a shelf (ADR 0015). On by default; does nothing on a Mac without one.
    var dropsOntoNotch: Bool {
        get { defaults.object(forKey: Key.dropsOntoNotch) as? Bool ?? true }
        set { set(newValue, forKey: Key.dropsOntoNotch) }
    }

    /// Whether `holdall://` links are carried out (ADR 0016). On by default; turned off, every link is refused.
    var acceptsLinks: Bool {
        get { defaults.object(forKey: Key.acceptsLinks) as? Bool ?? true }
        set { set(newValue, forKey: Key.acceptsLinks) }
    }

    /// Where a shelf opens that no drag opened (ADR 0013). Under the pointer by default.
    var newShelfLocation: NewShelfLocation {
        get { defaults.string(forKey: Key.newShelfLocation).flatMap(NewShelfLocation.init) ?? .pointer }
        set { set(newValue.rawValue, forKey: Key.newShelfLocation) }
    }

    /// Where the user last left a shelf. Not a setting, so changing it doesn't notify anyone.
    var lastShelfPlace: LastShelfPlace? {
        get { defaults.data(forKey: Key.lastShelfPlace).flatMap(LastShelfPlace.init(data:)) }
        set { defaults.set(try? newValue?.encoded(), forKey: Key.lastShelfPlace) }
    }

    var triggerModifier: TriggerModifier {
        get { defaults.string(forKey: Key.triggerModifier).flatMap(TriggerModifier.init) ?? .none }
        set {
            set(newValue.rawValue, forKey: Key.triggerModifier)
        }
    }

    /// Whether the first-run welcome card has been shown.
    var hasSeenWelcome: Bool {
        get { defaults.bool(forKey: Key.hasSeenWelcome) }
        set { defaults.set(newValue, forKey: Key.hasSeenWelcome) }
    }
}
