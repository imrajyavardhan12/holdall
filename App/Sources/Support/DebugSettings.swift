#if DEBUG
    import Activation
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: records shortcuts in the settings window by sending it key events, the way a
    /// user's key presses arrive, and logs what was taken, saved and registered at each step (ADR 0012). Restores
    /// the settings it changed afterwards.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugSettings YES
    ///
    /// With `layout` instead of `YES`, it only opens the Shortcuts pane and logs where each recorder is on screen, for
    /// real clicks and key presses from `holdall-qa-input`.
    ///
    /// The installed copy holds the default shortcuts, so beside it those show as taken (ADR 0008).
    enum DebugSettings {
        static let argumentKey = "HoldallDebugSettings"

        @MainActor
        static func performIfRequested(
            settings: @autoclosure () -> SettingsWindowController, coordinator: ShelfCoordinator,
            preferences: Preferences, hotKeys: HotKeyCenter
        ) {
            if UserDefaults.standard.string(forKey: argumentKey) == "layout" {
                logLayout(of: settings())
                return
            }
            guard UserDefaults.standard.bool(forKey: argumentKey) else { return }
            let settings = settings()
            let model = settings.model
            let saved = (preferences.shortcutBindings, preferences.usesKeyboardShortcuts, preferences.docksShelves)

            Task { @MainActor in
                preferences.usesKeyboardShortcuts = true
                settings.show(.shortcuts)
                try? await Task.sleep(for: .seconds(1))
                guard let window = settings.window, let newShelf = recorder(for: .newShelf, in: window),
                    let closeAll = recorder(for: .closeAllShelves, in: window)
                else {
                    Log.app.error("Settings check: no shortcut recorders in the window")
                    return
                }
                Log.app.notice(
                    "Settings check window: key=\(window.isKeyWindow, privacy: .public) title=\(window.title, privacy: .public)"
                )

                @MainActor func report(_ step: String, _ action: ShortcutAction = .newShelf) {
                    let state = [
                        "binding=\(preferences.shortcutBindings[action]?.displayString ?? "none")",
                        "registered=\(hotKeys.registered[action]?.displayString ?? "none")",
                        "taken=\(model.takenShortcuts.contains(action))",
                        "problem=\(model.recordingProblems[action] ?? "-")",
                    ]
                    Log.app.notice(
                        "Settings check \(step, privacy: .public): \(state.joined(separator: " "), privacy: .public)")
                }
                @MainActor func press(
                    _ keyCode: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [],
                    on recorder: ShortcutRecorderButton
                ) async {
                    recorder.performClick(nil)
                    try? await Task.sleep(for: .seconds(0.2))
                    send(keyCode, characters, modifiers, to: window)
                    try? await Task.sleep(for: .seconds(0.3))
                }

                newShelf.performClick(nil)
                try? await Task.sleep(for: .seconds(0.2))
                sendFlags([.control, .option], to: window)
                Log.app.notice(
                    "Settings check recording: recording=\(newShelf.isRecording, privacy: .public) focused=\(window.firstResponder === newShelf, privacy: .public) title=\(newShelf.title, privacy: .public) (⌃⌥…)"
                )
                newShelf.stopRecording()

                await press(0x08, "c", .command, on: newShelf)
                report("⌘C (refused: apps use it; binding=⌃⌥⌘N)")
                await press(0x0F, "r", [.control, .option, .command], on: newShelf)
                report("⌃⌥⌘R (refused: set for Restore Last Shelf)")
                await press(0x26, "j", [.control, .option], on: newShelf)
                report("⌃⌥J (binding=⌃⌥J registered=⌃⌥J)")
                await press(0x35, "\u{1b}", on: newShelf)
                report("Escape (cancelled, still ⌃⌥J recording=\(newShelf.isRecording))")
                await press(0x33, "\u{7f}", on: newShelf)
                report("Delete (binding=none registered=none)")

                // A shortcut Holdall holds arrives as a hot key, not a key press: it is recorded, not acted on.
                await press(
                    0x61, String(Character(Unicode.Scalar(0xF709)!)), [.control, .option, .command], on: newShelf)
                report("⌃⌥⌘F6 (binding=⌃⌥⌘F6 registered=⌃⌥⌘F6)")
                let shelvesBefore = coordinator.debugOpenShelves.count
                closeAll.performClick(nil)
                try? await Task.sleep(for: .seconds(0.2))
                hotKeys.onPress?(.newShelf)
                try? await Task.sleep(for: .seconds(0.3))
                Log.app.notice(
                    "Settings check hot key while recording: shelves \(shelvesBefore, privacy: .public) -> \(coordinator.debugOpenShelves.count, privacy: .public) (unchanged), recording=\(closeAll.isRecording, privacy: .public)"
                )
                report("hot key while recording Close All (refused: set for New Shelf)", .closeAllShelves)

                preferences.usesKeyboardShortcuts = false
                // SwiftUI disables the recorders on its next update.
                try? await Task.sleep(for: .seconds(0.3))
                Log.app.notice(
                    "Settings check shortcuts off: registered=\(hotKeys.registered.count, privacy: .public) recorderEnabled=\(newShelf.isEnabled, privacy: .public) (0, false)"
                )
                preferences.usesKeyboardShortcuts = true

                model.restoreDefaultShortcuts()
                try? await Task.sleep(for: .seconds(0.3))
                report("restored defaults (binding=⌃⌥⌘N; taken=true beside the installed copy)")

                preferences.docksShelves = false
                Log.app.notice("Settings check docking off: coordinator=\(coordinator.docksShelves, privacy: .public)")

                (preferences.shortcutBindings, preferences.usesKeyboardShortcuts, preferences.docksShelves) = saved
                newShelf.performClick(nil)
                try? await Task.sleep(for: .seconds(0.2))
                send(0x0D, "w", .command, to: window)
                try? await Task.sleep(for: .seconds(0.5))
                Log.app.notice(
                    "Settings check ⌘W while recording: visible=\(window.isVisible, privacy: .public) recording=\(ShortcutRecorderButton.recording != nil, privacy: .public) (true, false: recorded and refused)"
                )
                send(0x0D, "w", .command, to: window)
                try? await Task.sleep(for: .seconds(0.5))
                Log.app.notice("Settings check ⌘W: visible=\(window.isVisible, privacy: .public) (false)")
                settings.show()
                try? await Task.sleep(for: .seconds(0.3))
                newShelf.performClick(nil)
                settings.close()
                Log.app.notice(
                    "Settings check closed while recording: recording=\(ShortcutRecorderButton.recording != nil, privacy: .public) (false)"
                )
            }
        }

        /// Logs each recorder's centre in AppKit screen coordinates once the pane has settled.
        @MainActor
        private static func logLayout(of settings: SettingsWindowController) {
            settings.show(.shortcuts)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                guard let window = settings.window else { return }
                let places = ShortcutAction.allCases.compactMap { action -> String? in
                    guard let button = recorder(for: action, in: window) else { return nil }
                    let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
                    return "\(action.rawValue)=\(Int(frame.midX)),\(Int(frame.midY))"
                }
                Log.app.notice("Settings layout: \(places.joined(separator: " "), privacy: .public)")
            }
        }

        @MainActor
        private static func recorder(for action: ShortcutAction, in window: NSWindow) -> ShortcutRecorderButton? {
            let identifier = NSUserInterfaceItemIdentifier("shortcut.\(action.rawValue)")
            func find(in view: NSView) -> ShortcutRecorderButton? {
                if let button = view as? ShortcutRecorderButton, button.identifier == identifier { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }

        /// Sends a key press the way the system delivers one: through the application, so key equivalents get their
        /// turn first.
        @MainActor
        private static func send(
            _ keyCode: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags, to window: NSWindow
        ) {
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                    keyCode: keyCode)
            else { return }
            NSApp.sendEvent(event)
        }

        @MainActor
        private static func sendFlags(_ modifiers: NSEvent.ModifierFlags, to window: NSWindow) {
            guard
                let event = NSEvent.keyEvent(
                    with: .flagsChanged, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0x3B)
            else { return }
            NSApp.sendEvent(event)
        }
    }

    extension SettingsWindowController {
        /// Renders each pane, light and dark, to PNG files in `directory`. The toolbar isn't part of the render.
        func debugRender(to directory: URL) async {
            // Two ignored apps, so the list shows; put back afterwards.
            let preferences = model.preferences
            let ignored = preferences.ignoredApps
            var sample = ignored
            sample.add(IgnoredApps.App(bundleID: "com.apple.finder", name: "Finder"))
            sample.add(IgnoredApps.App(bundleID: "com.apple.Safari", name: "Safari"))
            preferences.ignoredApps = sample
            defer { preferences.ignoredApps = ignored }
            // Three watched folders, one with its rules open, one missing; put back afterwards.
            let downloads = UUID()
            folders.debugSetRows([
                WatchedFolders.Row(
                    id: downloads, name: "Downloads", path: "/Users/someone/Downloads", state: .watching,
                    rules: WatchRules(
                        match: .any,
                        criteria: [
                            .kind(is: true, .pdf), .name(.contains, "invoice"), .size(larger: true, bytes: 50_000_000),
                        ])),
                WatchedFolders.Row(
                    id: UUID(), name: "Screenshots", path: "/Users/someone/Desktop", state: .watching,
                    rules: .screenshots),
                WatchedFolders.Row(id: UUID(), name: "Scans", path: nil, state: .missing, rules: .everything),
            ])
            folders.expanded = downloads
            savedFolders.debugSetRows([
                SavedFolders.Row(id: UUID(), name: "Desktop", path: "/Users/someone/Desktop"),
                SavedFolders.Row(id: UUID(), name: "Invoices 2026", path: "/Users/someone/Documents/Invoices 2026"),
            ])
            defer {
                folders.expanded = nil
                folders.debugSetRows(nil)
                savedFolders.debugSetRows(nil)
            }
            show()
            for pane in Pane.allCases {
                self.pane = pane
                for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    window?.appearance = NSAppearance(named: appearance)
                    try? await Task.sleep(for: .seconds(0.8))
                    guard let view = window?.contentView else { continue }
                    view.layoutSubtreeIfNeeded()
                    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    let file = "settings-\(pane)-\(name).png"
                    try? rep.representation(using: .png, properties: [:])?.write(
                        to: directory.appendingPathComponent(file))
                    Log.app.notice(
                        "Snapshot \(file, privacy: .public): \(Int(view.bounds.width), privacy: .public)x\(Int(view.bounds.height), privacy: .public) title=\(self.window?.title ?? "-", privacy: .public)"
                    )
                }
            }
            window?.appearance = nil
            self.pane = .general
            close()
        }
    }
#endif
