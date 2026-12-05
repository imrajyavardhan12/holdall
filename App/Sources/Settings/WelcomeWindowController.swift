import AppKit
import SwiftUI

/// First-run welcome card introducing Holdall's gestures, actions, and Launch at Login so a menu-bar-only app never
/// launches silently without explanation. Also reopenable from About Holdall.
@MainActor
final class WelcomeWindowController: NSWindowController {
    private let model = WelcomeModel()

    init(openShelf: @escaping () -> Void, openSettings: @escaping () -> Void) {
        super.init(window: nil)
        let view = WelcomeView(
            model: model,
            openShelf: { [weak self] in
                self?.close()
                openShelf()
            },
            openSettings: { [weak self] in
                self?.close()
                openSettings()
            },
            dismiss: { [weak self] in
                self?.close()
            })
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        let window = CloseableUtilityWindow(contentViewController: hosting)
        window.title = "Welcome to Holdall"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        self.window = window
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        model.refresh()
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
private final class WelcomeModel: ObservableObject {
    @Published var launchesAtLogin = LaunchAtLogin.isEnabled

    func refresh() {
        launchesAtLogin = LaunchAtLogin.isEnabled
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.setEnabled(enabled)
        } catch {
            Log.app.error("Launch at login change failed: \(error.logCode, privacy: .public)")
            NSSound.beep()
        }
        refresh()
    }
}

private struct WelcomeView: View {
    @ObservedObject var model: WelcomeModel
    let openShelf: () -> Void
    let openSettings: () -> Void
    let dismiss: () -> Void

    private static let amber = Color(red: 0.90, green: 0.56, blue: 0.16)

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 68, height: 68)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)

                Text("Welcome to Holdall")
                    .font(.system(size: 22, weight: .bold))

                Text("Holdall lives quietly in your menu bar — ready whenever you drag.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(alignment: .leading, spacing: 12) {
                tipRow(
                    symbol: "hand.wave.fill",
                    title: "Shake to Open a Shelf",
                    detail: "Shake the pointer while dragging anything, or drop onto the notch or menu bar icon.")
                tipRow(
                    symbol: "command",
                    title: "Press ⌘K for Quick Actions",
                    detail:
                        "Extract text (OCR), strip EXIF metadata, convert images, merge PDFs, compress, or file away.")
                tipRow(
                    symbol: "pin.fill",
                    title: "Pin, Dock & Paste",
                    detail:
                        "Tuck shelves against screen edges, pin recurring ones, paste with ⌘V, and undo removals with ⌘Z."
                )
                tipRow(
                    symbol: "lock.shield.fill",
                    title: "Private by Design",
                    detail: "Runs sandboxed with zero Accessibility, Input Monitoring, or Screen Recording permissions."
                )
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Toggle(
                "Launch Holdall at login",
                isOn: Binding(get: { model.launchesAtLogin }, set: { model.setLaunchesAtLogin($0) })
            )
            .toggleStyle(.checkbox)

            HStack {
                Button("Settings…") { openSettings() }
                Spacer()
                Button("Open a Shelf") { openShelf() }
                Button("Get Started") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 24)
        .padding(.bottom, 20)
        .frame(width: 440)
    }

    private func tipRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Self.amber)
                .frame(width: 24, height: 24)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
