import AppKit
import SwiftUI

/// Compact, handcrafted About window replacing the standard AppKit panel.
@MainActor
final class AboutWindowController: NSWindowController {
    private let openWelcome: () -> Void

    init(openWelcome: @escaping () -> Void) {
        self.openWelcome = openWelcome
        let hosting = NSHostingController(rootView: AboutView(openWelcome: openWelcome))
        hosting.sizingOptions = [.preferredContentSize]
        let window = CloseableUtilityWindow(contentViewController: hosting)
        window.title = "About Holdall"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct AboutView: View {
    let openWelcome: () -> Void

    private var versionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    private var copyrightText: String {
        Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
            ?? "Copyright © 2026 Rajyavardhan Singh. MIT License."
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 76, height: 76)
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)

            VStack(spacing: 4) {
                Text("Holdall")
                    .font(.system(size: 20, weight: .bold))
                Text(versionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("A floating drag-and-drop shelf for macOS.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text("Sandboxed · Zero special permissions · Open source")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.quaternary.opacity(0.5), in: Capsule())

            HStack(spacing: 10) {
                Button("Welcome Guide…") { openWelcome() }
                Button("GitHub") {
                    if let url = URL(string: "https://github.com/imrajyavardhan12/holdall") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .padding(.top, 4)

            Text(copyrightText)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(.horizontal, 28)
        .padding(.top, 26)
        .padding(.bottom, 20)
        .frame(width: 340)
    }
}

/// Closes with ⌘W, matching `SettingsWindow` since Holdall has no main menu bar.
final class CloseableUtilityWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "w"
        else { return false }
        performClose(nil)
        return true
    }
}
