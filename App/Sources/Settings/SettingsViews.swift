import Activation
import ShelfCore
import SwiftUI
import UniformTypeIdentifiers

/// What the settings window shows beyond `Preferences`: login item state, apps that could be ignored, shortcut
/// status and recording problems.
@MainActor
final class SettingsModel: ObservableObject {
    let preferences: Preferences

    /// Actions whose shortcut another app holds (`HotKeyCenter.refused`), kept current by the app delegate.
    @Published var takenShortcuts: Set<ShortcutAction> = []
    /// Why the shortcut last recorded for an action wasn't taken; cleared by the next recording.
    @Published private(set) var recordingProblems: [ShortcutAction: String] = [:]
    @Published private(set) var launchesAtLogin = LaunchAtLogin.isEnabled
    @Published private(set) var loginItemNeedsApproval = LaunchAtLogin.requiresApproval
    /// Apps running now that aren't ignored yet, by name, offered for the ignored apps.
    @Published private(set) var appsToIgnore: [IgnoredApps.App] = []
    /// App icons by bundle ID, as they arrive.
    @Published private var icons: [String: NSImage] = [:]
    private var loadingIcons: Set<String> = []

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    /// Reads state that can change outside Holdall (System Settings › Login Items, the apps running).
    func refresh() {
        launchesAtLogin = LaunchAtLogin.isEnabled
        loginItemNeedsApproval = LaunchAtLogin.requiresApproval
        refreshAppsToIgnore()
    }

    // MARK: Ignored apps

    func ignore(_ app: IgnoredApps.App) {
        var ignored = preferences.ignoredApps
        ignored.add(app)
        preferences.ignoredApps = ignored
        refreshAppsToIgnore()
    }

    func stopIgnoring(_ app: IgnoredApps.App) {
        var ignored = preferences.ignoredApps
        ignored.remove(bundleID: app.bundleID)
        preferences.ignoredApps = ignored
        refreshAppsToIgnore()
    }

    /// Asks for an app that isn't running, and ignores it.
    func chooseAppToIgnore() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications", directoryHint: .isDirectory)
        panel.prompt = "Ignore"
        panel.message = "Choose an app that should never open a shelf when you drag from it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else {
            Log.app.error("No bundle ID in \(url.lastPathComponent, privacy: .public)")
            NSSound.beep()
            return
        }
        let name =
            bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        icons[bundleID] = NSWorkspace.shared.icon(forFile: url.path)
        ignore(IgnoredApps.App(bundleID: bundleID, name: name))
    }

    /// The app's icon, or a generic one until it arrives, or when Launch Services doesn't know the app.
    func icon(for bundleID: String) -> NSImage {
        if let icon = icons[bundleID] { return icon }
        loadIcon(for: bundleID)
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    /// Finding an app that isn't running and reading its icon touch its files, which may be on a drive that doesn't
    /// answer (a sleeping disk, a slow share), so it happens off the main thread, with a deadline.
    private func loadIcon(for bundleID: String) {
        guard loadingIcons.insert(bundleID).inserted else { return }
        Task { [weak self] in
            let data = try? await BlockingIO.fileSystem.run(until: .now + .seconds(10)) { () -> Data? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
                return Self.listIconData(NSWorkspace.shared.icon(forFile: url.path))
            }
            guard let self, let image = data.flatMap(NSImage.init(data:)) else { return }
            icons[bundleID] = image
        }
    }

    /// The icon drawn once at the size the list shows it (20 points, at 2x), as PNG data. An app's icon holds every
    /// size up to 1024 pixels; keeping all of them for a 20-point row would take tens of megabytes per app.
    private nonisolated static func listIconData(_ icon: NSImage) -> Data? {
        let points = NSSize(width: 20, height: 20)
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(points.width * 2), pixelsHigh: Int(points.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        // Before the context is made from it, which takes its scale from the size.
        bitmap.size = points
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        icon.draw(in: NSRect(origin: .zero, size: points))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }

    private func refreshAppsToIgnore() {
        let ignored = preferences.ignoredApps
        var seen: Set<String> = []
        appsToIgnore = NSWorkspace.shared.runningApplications
            .compactMap { running -> IgnoredApps.App? in
                guard running.activationPolicy == .regular, let bundleID = running.bundleIdentifier,
                    bundleID != Bundle.main.bundleIdentifier, !ignored.contains(bundleID: bundleID),
                    seen.insert(bundleID.lowercased()).inserted
                else { return nil }
                if let icon = running.icon { icons[bundleID] = icon }
                return IgnoredApps.App(bundleID: bundleID, name: running.localizedName ?? bundleID)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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
                Toggle("Drop onto the notch", isOn: $preferences.dropsOntoNotch)
            } header: {
                Text("Opening a Shelf")
            } footer: {
                Text(
                    "While dragging something, shake the pointer from side to side, or hold the key, to open a shelf under it. On a Mac with a notch, you can also drag it up into the notch and let go."
                )
                .settingsFootnote()
            }
            Section {
                if preferences.ignoredApps.apps.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                }
                ForEach(preferences.ignoredApps.apps, id: \.bundleID) { app in
                    HStack {
                        Image(nsImage: model.icon(for: app.bundleID)).resizable().frame(width: 20, height: 20)
                        Text(app.name)
                        Spacer()
                        Button {
                            model.stopIgnoring(app)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Stop Ignoring \(app.name)")
                        .accessibilityLabel("Stop Ignoring \(app.name)")
                    }
                }
                HStack {
                    Spacer()
                    Menu("Add App") {
                        ForEach(model.appsToIgnore, id: \.bundleID) { app in
                            Button {
                                model.ignore(app)
                            } label: {
                                Label {
                                    Text(app.name)
                                } icon: {
                                    Image(nsImage: model.icon(for: app.bundleID))
                                }
                            }
                        }
                        if !model.appsToIgnore.isEmpty { Divider() }
                        Button("Choose…") { model.chooseAppToIgnore() }
                    }
                    .fixedSize()
                }
            } header: {
                Text("Ignored Apps")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        "Dragging from these apps never opens a shelf, by shaking or by holding the key. ⌃⌥⌘N and the menu bar still do."
                    )
                    if preferences.ignoredAppsWereUnreadable {
                        Text("Your saved ignored apps couldn't be read, so none are ignored.")
                    }
                }
                .settingsFootnote()
            }
            Section {
                Toggle("Accept \(LinkReceiver.scheme ?? "holdall"):// links", isOn: $preferences.acceptsLinks)
            } header: {
                Text("Links")
            } footer: {
                Text(
                    "Other apps, scripts and web pages can open shelves and add text or web links to them with links such as \(LinkReceiver.scheme ?? "holdall")://new. A link can't read, remove or close anything."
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
                Picker("New shelves open", selection: $preferences.newShelfLocation) {
                    Text("Under the pointer").tag(NewShelfLocation.pointer)
                    Text("Where you last left one").tag(NewShelfLocation.lastPlace)
                }
            } footer: {
                Text(
                    "For ⌃⌥⌘N, the menu bar and restored shelves. A shelf opened by dragging always opens under the pointer, so you can drop on it."
                )
                .settingsFootnote()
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
