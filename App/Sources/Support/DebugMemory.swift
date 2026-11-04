#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: repeats a kind of shelf use many times, and logs `Memory check` lines: the app's
    /// memory footprint, and how many closed shelves are still alive. A footprint that keeps climbing once warmed up,
    /// or closed shelves that stay alive, mean something is kept that shouldn't be.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugMemory "empty,text,files,previews" -HoldallDebugMemoryCycles 200
    enum DebugMemory {
        static let argumentKey = "HoldallDebugMemory"
        static let cyclesKey = "HoldallDebugMemoryCycles"
        /// However much a shelf has been used: about 24 MB once a shelf has been open, plus a full thumbnail cache.
        private static let budget: UInt64 = 50 * 1024 * 1024

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard let list = UserDefaults.standard.string(forKey: argumentKey) else { return }
            let requested = UserDefaults.standard.integer(forKey: cyclesKey)
            let cycles = requested > 0 ? requested : 100

            Task { @MainActor in
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "MemoryCheck-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let files = list.contains("files") ? makeFiles(in: scratch) : []
                try? await Task.sleep(for: .seconds(2))

                for workload in list.split(separator: ",").map(String.init) {
                    await run(workload, cycles: cycles, files: files, scratch: scratch, coordinator: coordinator)
                }
                try? FileManager.default.removeItem(at: scratch)
                Log.app.notice("Memory check done")
            }
        }

        @MainActor
        private static func run(
            _ workload: String, cycles: Int, files: [URL], scratch: URL, coordinator: ShelfCoordinator
        ) async {
            guard ["empty", "text", "files", "previews"].contains(workload) else {
                Log.app.error("Memory check UNEXPECTED: no workload called \(workload, privacy: .public)")
                return
            }
            var closed: [WeakShelf] = []
            var failedToMake = 0
            let step = max(cycles / 10, 1)
            let start = footprint()
            Log.app.notice(
                "Memory check \(workload, privacy: .public) start footprint=\(megabytes(start), privacy: .public)")
            var warmed = start
            for cycle in 1...cycles {
                var content: DroppedContent?
                switch workload {
                case "text": content = .text("Memory check \(cycle)")
                case "files": content = .files(files)
                case "previews":
                    if let link = makeLinkWithBanner(number: cycle, in: scratch) {
                        content = .files([link])
                    } else {
                        failedToMake += 1
                    }
                default: break
                }
                let shelf =
                    content.map { coordinator.openShelf(holding: $0, at: nil) } ?? coordinator.openShelf(at: nil)
                // Long enough for thumbnails to be asked for and drawn.
                try? await Task.sleep(for: .seconds(workload == "files" ? 1 : workload == "previews" ? 0.3 : 0.1))
                closed.append(WeakShelf(shelf))
                shelf.close()
                try? await Task.sleep(for: .seconds(0.1))
                if cycle == step { warmed = footprint() }
                if cycle % step == 0 {
                    let alive = closed.filter { $0.shelf != nil }.count
                    Log.app.notice(
                        "Memory check \(workload, privacy: .public) cycle=\(cycle, privacy: .public) footprint=\(megabytes(footprint()), privacy: .public) closed-still-alive=\(alive, privacy: .public)"
                    )
                }
            }
            // Past anything still finishing up (storage cleanup waits 2 s after a close).
            try? await Task.sleep(for: .seconds(5))
            let end = footprint()
            let perCycle = Double(end) - Double(warmed)
            let cyclesAfterWarmup = max(cycles - step, 1)
            let alive = closed.filter { $0.shelf != nil }.count
            let verdict = end <= budget && alive == 0 && failedToMake == 0 ? "ok" : "UNEXPECTED"
            Log.app.notice(
                "Memory check \(verdict, privacy: .public) \(workload, privacy: .public) end footprint=\(megabytes(end), privacy: .public) (budget \(megabytes(budget), privacy: .public)) growth-after-warmup=\(Int(perCycle / 1024 / Double(cyclesAfterWarmup)), privacy: .public) KB/cycle closed-still-alive=\(alive, privacy: .public) failed-to-make=\(failedToMake, privacy: .public)"
            )
        }

        /// A dozen real pictures, large enough that drawing their thumbnails costs something. Drawn into a bitmap of
        /// their own, since images drawn through `NSImage` keep gigabytes of copies around here for a while.
        private static func makeFiles(in folder: URL) -> [URL] {
            (1...12).compactMap { index in
                guard
                    let context = CGContext(
                        data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return nil }
                context.setFillColor(
                    NSColor(hue: CGFloat(index) / 12, saturation: 0.7, brightness: 0.8, alpha: 1).cgColor)
                context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
                for step in 0..<40 {
                    context.setFillColor(
                        NSColor(hue: CGFloat(step) / 40, saturation: 0.5, brightness: 0.9, alpha: 0.5).cgColor)
                    context.fill(CGRect(x: step * 37, y: step * 29, width: 300, height: 220))
                }
                guard let image = context.makeImage() else { return nil }
                let url = folder.appendingPathComponent("Memory check \(index).png")
                guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
                    (try? png.write(to: url)) != nil
                else { return nil }
                return url
            }
        }

        /// A link file with a wide preview image as its icon, padded to a square as real ones are: the kind of item
        /// whose thumbnail is cropped from a much larger bitmap.
        @MainActor
        private static func makeLinkWithBanner(number: Int, in folder: URL) -> URL? {
            guard
                let context = CGContext(
                    data: nil, width: 1200, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.setFillColor(
                NSColor(hue: CGFloat(number % 20) / 20, saturation: 0.7, brightness: 0.8, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 1200, height: 300))
            guard let banner = context.makeImage() else { return nil }
            let url = folder.appendingPathComponent("Banner \(number).webloc")
            let preview = NSImage(cgImage: banner, size: NSSize(width: 1200, height: 300))
            guard (try? Data("Memory check".utf8).write(to: url)) != nil,
                NSWorkspace.shared.setIcon(LinkIcon.fitted(preview: preview), forFile: url.path, options: []),
                (try? CustomIconKind.preview.record(on: url)) != nil
            else { return nil }
            return url
        }

        private static func megabytes(_ bytes: UInt64) -> String {
            String(format: "%.1fMB", Double(bytes) / 1_048_576)
        }

        /// What `top` and Activity Monitor call the process's memory.
        private static func footprint() -> UInt64 {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(
                MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), raw, &count)
                }
            }
            return result == KERN_SUCCESS ? info.phys_footprint : 0
        }
    }

    @MainActor
    private struct WeakShelf {
        weak var shelf: ShelfController?
        init(_ shelf: ShelfController) { self.shelf = shelf }
    }
#endif
