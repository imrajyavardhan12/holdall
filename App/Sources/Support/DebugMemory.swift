#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: repeats a kind of shelf use many times, and logs `Memory check` lines: the memory
    /// the app holds, and how many closed shelves are still alive. Memory that keeps climbing over the second half of
    /// the cycles, or closed shelves that stay alive, mean something is kept that shouldn't be.
    ///
    /// The verdict goes by memory in use (allocated and not freed), over the second half. The footprint is logged
    /// too but not judged: it also counts freed memory the system hasn't taken back, so over the first forty cycles
    /// or so it climbs past where it settles (measured: 56 MB at cycle 40, then 37 MB from cycle 120 to 400, the heap
    /// no larger at 400 than at 120), and a run that happened to end near that peak failed for nothing.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugMemory "empty,text,files,previews" -HoldallDebugMemoryCycles 200
    ///
    /// `many` instead keeps one shelf of a thousand pictures open, collapsed, then with its list open and scrolled
    /// through (`ManyPictures`).
    enum DebugMemory {
        static let argumentKey = "HoldallDebugMemory"
        static let cyclesKey = "HoldallDebugMemoryCycles"
        /// Memory in use, however much a shelf has been used: about 15 MB measured, plus a full thumbnail cache.
        private static let budget: UInt64 = 32 * 1024 * 1024
        /// Growth per cycle over the second half that still counts as none: caches topping up, not a shelf kept.
        private static let growthAllowed = 8.0 * 1024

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
            if workload == "many" {
                await ManyPictures.run(in: scratch, coordinator: coordinator)
                return
            }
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
            // Warm by half way: the recent shelves are full after twenty closes, and the caches after about forty.
            let half = max(cycles / 2, 1)
            var warmed = inUse()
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
                if cycle == half { warmed = inUse() }
                if cycle % step == 0 {
                    let alive = closed.filter { $0.shelf != nil }.count
                    Log.app.notice(
                        "Memory check \(workload, privacy: .public) cycle=\(cycle, privacy: .public) footprint=\(megabytes(footprint()), privacy: .public) closed-still-alive=\(alive, privacy: .public)"
                    )
                }
            }
            // Past anything still finishing up (storage cleanup waits 2 s after a close).
            try? await Task.sleep(for: .seconds(5))
            let end = inUse()
            let perCycle = (Double(end) - Double(warmed)) / Double(max(cycles - half, 1))
            let alive = closed.filter { $0.shelf != nil }.count
            let verdict =
                end <= budget && perCycle <= growthAllowed && alive == 0 && failedToMake == 0 ? "ok" : "UNEXPECTED"
            Log.app.notice(
                "Memory check \(verdict, privacy: .public) \(workload, privacy: .public) end in-use=\(megabytes(end), privacy: .public) (budget \(megabytes(budget), privacy: .public)) growth-over-second-half=\(Int(perCycle / 1024), privacy: .public) KB/cycle (allowed \(Int(growthAllowed / 1024), privacy: .public)) footprint=\(megabytes(footprint()), privacy: .public) closed-still-alive=\(alive, privacy: .public) failed-to-make=\(failedToMake, privacy: .public)"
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

        static func megabytes(_ bytes: UInt64) -> String {
            String(format: "%.1fMB", Double(bytes) / 1_048_576)
        }

        /// Bytes allocated and not freed, in every malloc zone: what the app holds, unlike the footprint.
        static func inUse() -> UInt64 {
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(nil, &statistics)
            return UInt64(statistics.size_in_use)
        }

        /// What `top` and Activity Monitor call the process's memory.
        static func footprint() -> UInt64 {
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

    /// One shelf of a thousand pictures, as dropping that many files at once makes: what it holds collapsed, with
    /// its list open, and scrolled through, and that closing it gives all of it back. Logs `Memory check many` lines,
    /// then one verdict: previews held against what the pile and the list show, Quick Look requests left unanswered,
    /// and the memory in use after closing against the start. The footprint is logged too, but it also counts freed
    /// memory the system hasn't taken back yet.
    @MainActor
    enum ManyPictures {
        static let count = 1000
        /// In use once the shelf has closed, above the start. Measured: 16.7 MB, of which 11 MB are 64 KB buffers
        /// that were the same before previews followed the screen, and the rest mostly the closed shelf's bookmarks,
        /// kept for Recent Shelves. The thousand previews kept before were about 110 MB.
        private static let closedBudget: UInt64 = 24 * 1024 * 1024

        private struct Start {
            let footprint: UInt64
            let inUse: UInt64
        }

        static func run(in scratch: URL, coordinator: ShelfCoordinator) async {
            let folder = scratch.appendingPathComponent("Many")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Drained one at a time: undrained, making them took 500 MB, and what that left behind skewed the start.
            let files = (1...count).compactMap { number in autoreleasepool { makePicture(number: number, in: folder) } }
            guard files.count == count else {
                Log.app.error(
                    "Memory check UNEXPECTED many: made \(files.count, privacy: .public) of \(count) pictures")
                return
            }
            try? await Task.sleep(for: .seconds(2))
            let start = Start(footprint: DebugMemory.footprint(), inUse: DebugMemory.inUse())
            var problems: [String] = []
            // Held only in there, so that once closed, nothing here keeps the shelf alive.
            let closed = await exercise(
                coordinator.openShelf(holding: .files(files), at: nil), start: start, problems: &problems)
            try? await Task.sleep(for: .seconds(5))
            report("closed", start: start, held: nil)
            await checkCancelling(in: folder, problems: &problems)
            let kept = DebugMemory.inUse() &- min(DebugMemory.inUse(), start.inUse)
            if closed.shelf != nil { problems.append("the closed shelf is still alive") }
            if kept > closedBudget {
                problems.append("\(DebugMemory.megabytes(kept)) still in use after closing")
            }
            let verdict = problems.isEmpty ? "ok" : "UNEXPECTED"
            Log.app.notice(
                "Memory check \(verdict, privacy: .public) many: \(problems.isEmpty ? "previews follow what is shown" : problems.joined(separator: "; "), privacy: .public)"
            )
        }

        private static func exercise(
            _ shelf: ShelfController, start: Start, problems: inout [String]
        ) async -> WeakShelf {
            guard let view = shelf.debugShelfView else {
                problems.append("no shelf view")
                return WeakShelf(shelf)
            }
            await settle { view.debugThumbnailCount }
            report("collapsed", start: start, held: view.debugThumbnailCount)
            // Every one is a picture, so every one it keeps has a preview.
            if view.debugThumbnailCount != PileLayout.previewedItems(of: shelf.items).count {
                problems.append("the pile holds \(view.debugThumbnailCount) previews")
            }

            shelf.expand()
            let list = shelf.debugItemList
            list.mode = .grid
            await settleList(list)
            report("list-open", start: start, held: list.debugImageCounts.held)
            // An open list collapses at a click elsewhere, if that's set: the rest would measure a collapsed list.
            guard shelf.isExpanded else {
                problems.append("the list was collapsed, by a click elsewhere? Run it again without clicking")
                shelf.close()
                return WeakShelf(shelf)
            }
            check(list, at: "open", problems: &problems)

            // Through to the end half a screen at a time, as someone scrolling would.
            var index = 0
            while index < list.debugEntryCount, shelf.isExpanded {
                list.debugScroll(to: index)
                try? await Task.sleep(for: .seconds(0.15))
                index += max(list.debugVisibleCount / 2, 1)
            }
            list.debugScroll(to: list.debugEntryCount - 1)
            await settleList(list)
            report("list-scrolled", start: start, held: list.debugImageCounts.held)
            guard shelf.isExpanded else {
                problems.append("the list was collapsed while scrolling, by a click elsewhere? Run it again")
                shelf.close()
                return WeakShelf(shelf)
            }
            check(list, at: "scrolled", problems: &problems)

            // A change to the shelf reloads the list, which then can't say what it shows for a moment: what is on
            // screen keeps its previews meanwhile, instead of showing icons until they are made again.
            list.debugRemoveFirstItem()
            if list.debugShownWithoutImage != 0 {
                problems.append("a change left \(list.debugShownWithoutImage) entries on screen without previews")
            }
            await settleList(list)
            check(list, at: "changed", problems: &problems)

            // Grid to list and back: a table put back reports nothing of what it shows unless asked.
            for mode in [ItemListMode.list, .grid, .list] {
                list.mode = mode
                await settleList(list)
                check(list, at: "switched to \(mode)", problems: &problems)
            }
            list.mode = .grid

            shelf.collapse()
            try? await Task.sleep(for: .seconds(1))
            report("collapsed-again", start: start, held: view.debugThumbnailCount + list.debugImageCounts.held)

            shelf.close()
            return WeakShelf(shelf)
        }

        /// What `PreviewKeeping` allows, from what is on screen now; every entry on screen with its preview; and every
        /// request Quick Look was asked, even cancelled, answered.
        private static func check(_ list: ItemListView, at step: String, problems: inout [String]) {
            let visible = list.debugVisibleCount
            let allowed = visible + 2 * max(visible, PreviewKeeping.minimumMargin)
            let held = list.debugImageCounts.held
            if visible == 0 || held > allowed {
                problems.append("the list \(step) holds \(held) previews with \(visible) on screen")
            }
            if list.debugShownWithoutImage != 0 {
                problems.append("the list \(step) shows \(list.debugShownWithoutImage) entries without previews")
            }
            if ThumbnailProvider.debugRequestsRunning != 0 {
                problems.append("\(ThumbnailProvider.debugRequestsRunning) Quick Look requests unanswered")
            }
        }

        /// A load cancelled while Quick Look works on a large picture cancels Quick Look's request too, and gets
        /// nothing back.
        private static func checkCancelling(in folder: URL, problems: inout [String]) async {
            guard let large = makePicture(number: 0, in: folder, width: 6000, height: 6000) else {
                problems.append("couldn't make a large picture")
                return
            }
            let provider = ThumbnailProvider()
            let cancelledBefore = ThumbnailProvider.debugRequestsCancelled
            let runningBefore = ThumbnailProvider.debugRequestsRunning
            let load = Task { await provider.load(large, side: 64, scale: 2) }
            // Cancelled once Quick Look was asked: the file's look is read first.
            for _ in 0..<200 where ThumbnailProvider.debugRequestsRunning <= runningBefore {
                try? await Task.sleep(for: .milliseconds(5))
            }
            if ThumbnailProvider.debugRequestsRunning <= runningBefore {
                problems.append("the load never asked Quick Look within a second")
            }
            load.cancel()
            let result = await load.value
            let cancelled = ThumbnailProvider.debugRequestsCancelled - cancelledBefore
            Log.app.notice(
                "Memory check many cancelling: requests-cancelled=\(cancelled, privacy: .public) got-preview=\(result != nil, privacy: .public) quick-look-running=\(ThumbnailProvider.debugRequestsRunning, privacy: .public)"
            )
            if cancelled != 1 || ThumbnailProvider.debugRequestsRunning != 0 {
                problems.append("a cancelled load cancelled \(cancelled) Quick Look requests")
            }
        }

        private static func settleList(_ list: ItemListView) async {
            await settle { list.debugImageCounts.held + list.debugImageCounts.loading * 1_000_000 }
        }

        private static func report(_ step: String, start: Start, held: Int?) {
            let footprint = DebugMemory.footprint()
            let used = DebugMemory.inUse()
            Log.app.notice(
                "Memory check many \(step, privacy: .public) in-use=\(DebugMemory.megabytes(used), privacy: .public) (+\(DebugMemory.megabytes(used &- min(used, start.inUse)), privacy: .public)) footprint=\(DebugMemory.megabytes(footprint), privacy: .public) (+\(DebugMemory.megabytes(footprint &- min(footprint, start.footprint)), privacy: .public)) previews-held=\(held.map(String.init) ?? "-", privacy: .public) quick-look-running=\(ThumbnailProvider.debugRequestsRunning, privacy: .public) cancelled=\(ThumbnailProvider.debugRequestsCancelled, privacy: .public)"
            )
        }

        /// Waits until `value` has stopped changing for two seconds, or a minute at most.
        private static func settle(_ value: () -> Int) async {
            var last = value()
            var steady = 0
            for _ in 0..<240 {
                try? await Task.sleep(for: .seconds(0.25))
                let now = value()
                steady = now == last ? steady + 1 : 0
                last = now
                if steady >= 8 { return }
            }
            Log.app.error("Memory check UNEXPECTED many: still changing after a minute")
        }

        /// A small picture of its own, so that each has a preview of its own to make.
        static func makePicture(number: Int, in folder: URL, width: Int = 400, height: Int = 300) -> URL? {
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.setFillColor(
                NSColor(hue: CGFloat(number % 97) / 97, saturation: 0.7, brightness: 0.8, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(NSColor.white.withAlphaComponent(0.6).cgColor)
            context.fill(CGRect(x: number % 300, y: number % 200, width: 100, height: 100))
            guard let image = context.makeImage(),
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { return nil }
            let url = folder.appendingPathComponent("Picture \(number).png")
            return (try? png.write(to: url)) != nil ? url : nil
        }
    }

    @MainActor
    private struct WeakShelf {
        weak var shelf: ShelfController?
        init(_ shelf: ShelfController) { self.shelf = shelf }
    }
#endif
