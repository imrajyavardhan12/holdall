import Activation
import AppKit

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

/// Typed access to user settings stored in `UserDefaults`.
@MainActor
final class Preferences {
    private enum Key {
        static let shakeSensitivity = "shakeSensitivity"
        static let triggerModifier = "triggerModifier"
        static let shelfAppearance = "shelfAppearance"
        static let fetchesLinkPreviews = "fetchesLinkPreviews"
    }

    /// Stored value for a disabled shake gesture.
    private static let shakeOff = "off"

    private let defaults: UserDefaults

    /// Called after any setting changes.
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// `nil` when the shake gesture is turned off.
    var shakeSensitivity: DragActivationMonitor.Sensitivity? {
        get {
            guard let raw = defaults.string(forKey: Key.shakeSensitivity) else { return .standard }
            return raw == Self.shakeOff ? nil : DragActivationMonitor.Sensitivity(rawValue: raw) ?? .standard
        }
        set {
            defaults.set(newValue?.rawValue ?? Self.shakeOff, forKey: Key.shakeSensitivity)
            onChange?()
        }
    }

    var shelfAppearance: ShelfAppearance {
        get { ShelfAppearance(storedValue: defaults.string(forKey: Key.shelfAppearance)) }
        set {
            defaults.set(newValue.rawValue, forKey: Key.shelfAppearance)
            onChange?()
        }
    }

    /// Fetch page titles and preview images for dropped links. On by default.
    var fetchesLinkPreviews: Bool {
        get { defaults.object(forKey: Key.fetchesLinkPreviews) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Key.fetchesLinkPreviews)
            onChange?()
        }
    }

    var triggerModifier: TriggerModifier {
        get { defaults.string(forKey: Key.triggerModifier).flatMap(TriggerModifier.init) ?? .none }
        set {
            defaults.set(newValue.rawValue, forKey: Key.triggerModifier)
            onChange?()
        }
    }
}
