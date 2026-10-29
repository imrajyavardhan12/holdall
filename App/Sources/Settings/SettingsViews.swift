import Activation
import SwiftUI

/// What the settings window shows beyond `Preferences`: login item state, shortcut status and recording problems.
@MainActor
final class SettingsModel: ObservableObject {
    let preferences: Preferences

    /// Actions whose shortcut another app holds (`HotKeyCenter.refused`), kept current by the app delegate.
    @Published var takenShortcuts: Set<ShortcutAction> = []
    /// Why the shortcut last recorded for an action wasn't taken; cleared by the next recording.
    @Published private(set) var recordingProblems: [ShortcutAction: String] = [:]
    @Published private(set) var launchesAtLogin = LaunchAtLogin.isEnabled
    @Published private(set) var loginItemNeedsApproval = LaunchAtLogin.requiresApproval

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    /// Reads state that can change outside Holdall (System Settings › Login Items).
    func refresh() {
        launchesAtLogin = LaunchAtLogin.isEnabled
        loginItemNeedsApproval = LaunchAtLogin.requiresApproval
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.setEnabled(enabled)
        } catch {
            Log.app.error("Launch at login change failed: \(error.localizedDescription, privacy: .public)")
            NSAlert(error: error).runModal()
        }
        refresh()
    }

    /// Takes a recorded shortcut for `action`, or `nil` for none, unless it can't be had; then says why and keeps the
    /// one it has.
    func record(_ shortcut: Activation.KeyboardShortcut?, for action: ShortcutAction) {
        var bindings = preferences.shortcutBindings
        if let shortcut, let problem = bindings.problem(with: shortcut, for: action) {
            recordingProblems[action] = problem.message(for: shortcut)
            Log.app.notice(
                "Shortcut \(shortcut.displayString, privacy: .public) for \(action.rawValue, privacy: .public) refused: \(String(describing: problem), privacy: .public)"
            )
            NSSound.beep()
            return
        }
        recordingProblems[action] = nil
        bindings[action] = shortcut
        preferences.shortcutBindings = bindings
    }

    func restoreDefaultShortcuts() {
        recordingProblems = [:]
        var bindings = preferences.shortcutBindings
        bindings.restoreDefaults()
        preferences.shortcutBindings = bindings
    }
}

// MARK: Panes

/// Launch at login and the ways a shelf opens.
struct GeneralSettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var preferences: Preferences

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Launch at login",
                    isOn: Binding(get: { model.launchesAtLogin }, set: { model.setLaunchesAtLogin($0) }))
                if model.loginItemNeedsApproval {
                    LabeledContent {
                        Button("Open Login Items") { LaunchAtLogin.openSystemSettings() }
                    } label: {
                        Text("Waiting for your approval in System Settings")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Picker("Shake to open", selection: $preferences.shakeSensitivity) {
                    Text("Off").tag(DragActivationMonitor.Sensitivity?.none)
                    Divider()
                    ForEach(DragActivationMonitor.Sensitivity.allCases, id: \.self) { sensitivity in
                        Text(sensitivity.title).tag(Optional(sensitivity))
                    }
                }
                Picker("Open while holding", selection: $preferences.triggerModifier) {
                    ForEach(TriggerModifier.allCases, id: \.self) { modifier in
                        Text(modifier.title).tag(modifier)
                    }
                }
            } header: {
                Text("Opening a Shelf")
            } footer: {
                Text(
                    "While dragging something, shake the pointer from side to side, or hold the key, to open a shelf under it."
                )
                .settingsFootnote()
            }
        }
        .settingsPane()
    }
}

/// How shelves look and behave.
struct ShelvesSettingsView: View {
    @ObservedObject var preferences: Preferences

    var body: some View {
        Form {
            Section {
                Picker("Background", selection: $preferences.shelfAppearance) {
                    ForEach(ShelfAppearance.allCases, id: \.self) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section {
                Toggle("Dock at the screen edges", isOn: $preferences.docksShelves)
            } footer: {
                Text(
                    "Drag a shelf past the left or right edge of the screen to tuck it in there. Hold ⌘ when you let go to leave it where it is."
                )
                .settingsFootnote()
            }
            Section {
                Toggle("Close the item list when clicking outside", isOn: $preferences.collapsesItemListOnOutsideClick)
                Toggle("Show link previews", isOn: $preferences.fetchesLinkPreviews)
            } footer: {
                Text("Link previews fetch the title and preview image of dropped links from the web.")
                    .settingsFootnote()
            }
        }
        .settingsPane()
    }
}

/// The global keyboard shortcuts, each recordable (ADR 0011, 0012).
struct ShortcutsSettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var preferences: Preferences

    var body: some View {
        Form {
            Section {
                Toggle("Use keyboard shortcuts", isOn: $preferences.usesKeyboardShortcuts)
            } footer: {
                Text("They work in any app. Click a shortcut, then press the new keys: two of ⌃ ⌥ ⌘ and a key.")
                    .settingsFootnote()
            }
            Section {
                ForEach(ShortcutAction.allCases, id: \.self) { action in
                    row(for: action)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if preferences.shortcutsWereUnreadable {
                        Text("Your saved shortcuts couldn't be read, so the defaults are in use.")
                            .settingsFootnote()
                    }
                    HStack {
                        Spacer()
                        Button("Restore Defaults") { model.restoreDefaultShortcuts() }
                            .disabled(preferences.shortcutBindings.isDefault)
                    }
                }
            }
            .disabled(!preferences.usesKeyboardShortcuts)
        }
        .settingsPane()
    }

    private func row(for action: ShortcutAction) -> some View {
        let shortcut = preferences.shortcutBindings[action]
        return LabeledContent {
            HStack(spacing: 4) {
                ShortcutRecorder(action: action, shortcut: shortcut) { model.record($0, for: action) }
                    .frame(width: 150)
                Button {
                    model.record(nil, for: action)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Clear Shortcut")
                .accessibilityLabel("Clear Shortcut")
                .opacity(shortcut == nil ? 0 : 1)
                .disabled(shortcut == nil)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.settingsTitle)
                if let problem = model.recordingProblems[action] {
                    Text(problem).font(.caption).foregroundStyle(.red)
                } else if let shortcut, preferences.usesKeyboardShortcuts, model.takenShortcuts.contains(action) {
                    Text("\(shortcut.displayString) is in use by another app").font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

// MARK: Text

extension ShortcutAction {
    var settingsTitle: String {
        switch self {
        case .newShelf: "New Shelf"
        case .newShelfFromClipboard: "New Shelf from Clipboard"
        case .reopenLastShelf: "Restore Last Shelf"
        case .closeAllShelves: "Close All Shelves"
        }
    }
}

extension ShortcutProblem {
    func message(for shortcut: Activation.KeyboardShortcut) -> String {
        switch self {
        case .unsupportedKey: "That key can't be part of a shortcut"
        case .needsCommandOrControl: "A shortcut needs ⌘ or ⌃"
        case .needsAnotherModifier: "Apps use \(shortcut.displayString); hold two of ⌃ ⌥ ⌘"
        case .usedBy(let other): "\(shortcut.displayString) is set for \(other.settingsTitle)"
        }
    }
}

extension DragActivationMonitor.Sensitivity {
    var title: String {
        switch self {
        case .standard: "Standard"
        case .high: "Sensitive"
        case .highest: "Most Sensitive"
        }
    }
}

extension View {
    fileprivate func settingsPane() -> some View {
        formStyle(.grouped)
            .scrollDisabled(true)
            .frame(width: SettingsWindowController.paneWidth)
            .fixedSize(horizontal: false, vertical: true)
    }

    fileprivate func settingsFootnote() -> some View {
        font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
