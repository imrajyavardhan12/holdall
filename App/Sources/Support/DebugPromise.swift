#if DEBUG
    import AppKit
    import ShelfCore
    import UniformTypeIdentifiers

    /// QA hook, Debug builds only: drops file promises that answer in ways real sources can (several files from one
    /// promise, a failure then a file, a file after the fallback picture stood in for it), from a background queue
    /// as AppKit answers, onto shelves, and logs `Promise check` lines: what each shelf holds and which files are
    /// still on disk. Holdall crashing here means a promise callback is main-actor isolated.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugPromise YES
    enum DebugPromise {
        static let argumentKey = "HoldallDebugPromise"

        /// Answers a promise with files written at once, failures, and files written after a delay.
        private final class ScriptedReceiver: NSFilePromiseReceiver {
            enum Answer {
                case file(String)
                case failure
                case fileAfter(String, seconds: Double)
            }

            var answers: [Answer] = []
            var names: [String] = []

            override var fileNames: [String] { names }

            /// Answers on `operationQueue`, as AppKit does: never on the main thread.
            override func receivePromisedFiles(
                atDestination destinationDir: URL, options: [AnyHashable: Any] = [:], operationQueue: OperationQueue,
                reader: @escaping (URL, (any Error)?) -> Void
            ) {
                // AppKit's reader isn't marked Sendable, yet AppKit itself calls it on `operationQueue`; this stand-in
                // must do the same to test the real path. Safe: the reader only hops to the main actor.
                nonisolated(unsafe) let reader = reader
                for answer in answers {
                    operationQueue.addOperation {
                        switch answer {
                        case .file(let name):
                            let file = destinationDir.appendingPathComponent(name)
                            try? Data(name.utf8).write(to: file)
                            reader(file, nil)
                        case .failure:
                            reader(destinationDir.appendingPathComponent("failed"), CocoaError(.fileWriteUnknown))
                        case .fileAfter(let name, let seconds):
                            Thread.sleep(forTimeInterval: seconds)
                            let file = destinationDir.appendingPathComponent(name)
                            try? Data(name.utf8).write(to: file)
                            reader(file, nil)
                        }
                    }
                }
            }
        }

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey), let screen = NSScreen.main else { return }
            let visible = screen.visibleFrame

            @MainActor func receiver(_ answers: [ScriptedReceiver.Answer], named names: [String]) -> ScriptedReceiver {
                let receiver = ScriptedReceiver()
                receiver.answers = answers
                receiver.names = names
                return receiver
            }
            @MainActor func shelf(_ receivers: ScriptedReceiver..., fallback: InlineImage? = nil, offset: Double)
                -> ShelfController
            {
                let shelf = coordinator.openShelf(at: CGPoint(x: visible.midX + offset, y: visible.midY - 150))
                shelf.ingest(.promises(receivers, fallback: fallback))
                return shelf
            }
            @MainActor func report(_ step: String, _ shelf: ShelfController, expecting names: [String]) {
                let held = shelf.items.map(\.url.lastPathComponent).sorted()
                let onDisk = shelf.items.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) }
                let passed = held == names.sorted() && onDisk
                Log.app.notice(
                    "Promise check \(passed ? "ok" : "UNEXPECTED", privacy: .public) \(step, privacy: .public): holds \(held.joined(separator: ", "), privacy: .public) all on disk=\(onDisk, privacy: .public)"
                )
            }

            Task { @MainActor in
                let named = shelf(
                    receiver([.file("first.txt"), .file("second.txt")], named: ["first.txt", "second.txt"]),
                    offset: -300)
                let unnamed = shelf(receiver([.file("one.txt"), .file("two.txt")], named: []), offset: -100)
                let recovered = shelf(
                    receiver([.failure, .file("kept.txt")], named: ["lost.txt", "kept.txt"]), offset: 100)
                // A picture stands in after 8 s; the file itself comes at 10 s and is deleted alone.
                let picture = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
                    NSColor.systemOrange.setFill()
                    rect.fill()
                    return true
                }
                let png = picture.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(
                    using: .png, properties: [:])
                let fallback = png.map { InlineImage(data: $0, type: .png, suggestedName: "Stand-in") }
                let late = shelf(
                    receiver([.fileAfter("late.txt", seconds: 10)], named: ["late.txt"]), fallback: fallback,
                    offset: 300)
                // Two named files, both after the fallback: one picture can't stand in for both, so both are kept.
                let lateTwo = shelf(
                    receiver(
                        [.fileAfter("late-a.txt", seconds: 10), .fileAfter("late-b.txt", seconds: 10)],
                        named: ["late-a.txt", "late-b.txt"]), fallback: fallback, offset: -300)
                // The named count isn't reliable: a file past it is kept.
                let extra = shelf(
                    receiver([.file("named.txt"), .file("extra.txt")], named: ["named.txt"]), offset: -100)
                // Two receivers in one drag share one folder, as AppKit requires.
                let pair = shelf(
                    receiver([.file("a.txt")], named: ["a.txt"]), receiver([.file("b.txt")], named: ["b.txt"]),
                    offset: 100)

                try? await Task.sleep(for: .seconds(1))
                report("two files, both named", named, expecting: ["first.txt", "second.txt"])
                report("two files, none named", unnamed, expecting: ["one.txt", "two.txt"])
                report("a failure, then a file", recovered, expecting: ["kept.txt"])
                report("more files than named", extra, expecting: ["extra.txt", "named.txt"])
                report("two receivers in one drop", pair, expecting: ["a.txt", "b.txt"])
                let folders = Set(pair.items.map { $0.url.deletingLastPathComponent() })
                Log.app.notice(
                    "Promise check \(folders.count == 1 ? "ok" : "UNEXPECTED", privacy: .public) one folder per drop: \(folders.count, privacy: .public) folder(s)"
                )

                try? await Task.sleep(for: .seconds(11))
                report("file after its fallback", late, expecting: ["Stand-in.png"])
                report(
                    "two named files after their fallback", lateTwo,
                    expecting: ["Stand-in.png", "late-a.txt", "late-b.txt"])
                Log.app.notice("Promise check done")
                for shelf in [named, unnamed, recovered, late, lateTwo, extra, pair] { shelf.close() }
            }
        }
    }
#endif
