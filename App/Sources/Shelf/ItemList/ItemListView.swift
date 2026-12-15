import AppKit
import QuickLookUI
import ShelfCore

@MainActor
protocol ItemListViewDelegate: AnyObject {
    func itemListView(_ view: ItemListView, removeItemsWithIDs ids: Set<UUID>)
    func itemListView(_ view: ItemListView, moveItemsToNewShelf ids: Set<UUID>)
    /// Throws when the name is refused or the file can't be renamed.
    func itemListView(_ view: ItemListView, renameItemWithID id: UUID, to name: String) throws
    func itemListView(_ view: ItemListView, didDragOutItemsWithIDs ids: Set<UUID>, operation: NSDragOperation)
    func itemListView(_ view: ItemListView, didSwitchTo mode: ItemListMode)
    func itemListView(_ view: ItemListView, didSwitchSortTo sort: ItemSort)
    func itemListViewDidRequestCollapse(_ view: ItemListView)
    /// The actions offered for `entries` (ADR 0021).
    func itemListView(_ view: ItemListView, actionChoicesFor entries: [ItemListEntry]) -> [ActionRunner.Choice]
    func itemListView(_ view: ItemListView, run action: ShelfAction, on entries: [ItemListEntry])
    /// Stops the action running on the shelf; `false` when none was.
    func itemListViewStopAction(_ view: ItemListView) -> Bool
}

/// A shelf's expanded state: every item as a grid or list, with Quick Look, rename, remove, reveal and
/// open. Folders on the shelf can be opened and browsed (read-only).
///
/// The view owns presentation state only. Changes to the shelf itself (remove, rename, items dragged
/// away) go to the delegate, which updates the shelf and hands back its new items via `setShelfItems`.
final class ItemListView: NSView {
    weak var delegate: ItemListViewDelegate?

    var mode: ItemListMode = .grid {
        didSet {
            guard mode != oldValue else { return }
            if hasConfiguredSubviews {
                modeToggle.mode = mode
            }
            if activeBrowser != nil {
                installBrowser(keepingSelection: true)
            }
        }
    }

    var sort: ItemSort = .added {
        didSet {
            guard sort != oldValue else { return }
            renderSortButton()
            reapplySort()
        }
    }

    /// Whether dropped content is still arriving; shown in the footer.
    var isReceiving = false {
        didSet { if isReceiving != oldValue { renderFooter() } }
    }

    private(set) var entries: [ItemListEntry] = []
    /// Full sorted entries of the current view (top-level shelf or open folder), before applying `filterQuery`.
    private var unfilteredEntries: [ItemListEntry] = []
    /// Where each entry's file is in `entries`. Each file is listed once: a shelf holds each item once, and a folder
    /// lists each child once.
    private var entryIndexes: [URL: Int] = [:]
    private var isFilterOpen = false
    private var filterQuery = ""
    private var shelfItems: [ShelfItem] = []
    /// Original listing order of the currently open folder, so switching back to Date Added restores it.
    private var folderEntries: [ItemListEntry] = []
    /// The shelf's items changed while the list was out of view: its entries are made when it shows.
    private var entriesAreStale = false
    /// The entry made for each shelf item, by item.
    private var shelfEntries: [UUID: ItemListEntry] = [:]
    /// The folders opened from the shelf, and whether the open one is still being listed.
    private var navigation = FolderNavigation()
    /// The latest folder listing. Cancelled once superseded, so one still waiting for its turn never runs.
    private var listingTask: Task<Void, Never>?
    /// What a drag out of the list carries, kept from when it began.
    private var draggedEntries: [ItemListEntry] = []
    /// The shelf changed during a rename; the list catches up when it ends.
    private var needsShelfRefresh = false
    /// The entry whose name is being edited, while `renameEditor` is set.
    private var renamingEntryID: String?
    /// Whether the list is open; previews and sizes load only then.
    private var isShowing = false

    private let thumbnails: ThumbnailProvider
    private var images: [URL: (image: NSImage, isPreview: Bool)] = [:]
    private var facts: [URL: ItemFacts] = [:]
    /// `ItemFacts.guessedKind` by lowercased extension, "/" for folders ("" is a file without one): rows ask on every
    /// refresh and scroll.
    private var guessedKinds: [String: String] = [:]
    // Images and facts load separately: facts can wait long for a turn.
    private var imageLoads: [URL: Task<Void, Never>] = [:]
    /// Loads started for entries off screen, which wait behind those on screen: promoted in place when they come into
    /// view without cancelling work Quick Look has already started.
    private var loadsAhead: Set<URL> = []
    /// Entries whose file couldn't be read (missing, permission denied, or unreachable volume): held in the viewport
    /// window so scrolling doesn't re-query them on every tick.
    private var unreadableImages: Set<URL> = []
    /// An open waiting to learn whether its entry is a folder (`openSelection`).
    private var pendingOpen: (id: UUID, task: Task<Void, Never>)?
    /// What the browser last said it shows, for the moments it can't say (just after a reload).
    private var lastVisibleIndexes = IndexSet()
    private var factsLoads: [URL: Task<Void, Never>] = [:]
    /// Which entries' facts to read next, and how many at once: at most as many as the lane runs, so that reads kept
    /// for rows on screen never wait in it behind this list's own. Restarted whenever the entries change or loads are
    /// dropped.
    private var factsOrder = LoadOrder(
        limit: BlockingIO.itemFacts.limit - ItemListView.factsKeptForScreen,
        keptForScreen: ItemListView.factsKeptForScreen)
    private static let factsKeptForScreen = 2
    private var renameEditor: RenameEditor?
    private var statusMessage: String?
    /// Whether the status message reports a failure (red) or is just informative.
    private var statusIsError = true
    private var statusResetTask: Task<Void, Never>?
    /// What an action running on the shelf is doing, shown in the footer until it ends.
    private var activityMessage: String?
    /// The command palette, while it's open, and the entries it acts on.
    private var palette: (view: CommandPaletteView, entries: [ItemListEntry])?

    /// Built lazily on first expand so opening a collapsed shelf pays no AppKit/Auto Layout cost for the list.
    private var hasConfiguredSubviews = false
    private lazy var header = NSView()
    private lazy var backButton = NSButton()
    private lazy var titleField = PassthroughLabel(labelWithString: "")
    private lazy var filterButton = NSButton()
    private lazy var sortButton = NSButton()
    private lazy var modeToggle = ModeToggle()
    private lazy var collapseButton = NSButton()
    private lazy var filterBar = NSView()
    private lazy var filterIcon = NSImageView()
    private lazy var filterField = NSTextField()
    private lazy var filterClearButton = NSButton()
    private var filterBarHeightConstraint: NSLayoutConstraint?
    private lazy var footerField = PassthroughLabel(labelWithString: "")
    private lazy var activityBar = NSStackView()
    private lazy var activitySpinner = NSProgressIndicator()
    private lazy var activityField = PassthroughLabel(labelWithString: "")
    private lazy var stopActionButton = NSButton()
    private lazy var emptyField = PassthroughLabel(labelWithString: "")
    private lazy var grid = ItemGridBrowser()
    private lazy var table = ItemTableBrowser()
    private var activeBrowser: ItemBrowser?
    private lazy var browserContainer = NSView()

    private var browser: ItemBrowser {
        if let activeBrowser { return activeBrowser }
        installBrowser(keepingSelection: false)
        return activeBrowser!
    }

    /// Side of the thumbnails requested for tiles and rows.
    private static let thumbnailSide: CGFloat = 64
    static let headerHeight: CGFloat = 40
    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    init(thumbnails: ThumbnailProvider) {
        self.thumbnails = thumbnails
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Public interface

    func setShelfItems(_ items: [ShelfItem]) {
        shelfItems = items
        // While a name is being typed, the list waits: reloading it would end the edit. Content arriving
        // from an earlier drop shows as soon as the rename ends.
        guard renameEditor == nil else {
            needsShelfRefresh = true
            return
        }
        applyShelfItems()
    }

    private func applyShelfItems() {
        needsShelfRefresh = false
        // The open folder's shelf item was removed: back to the top, leaving nothing of the folder behind.
        if !navigation.isAtTop, navigation.shelfChanged(holding: shelfItems.map(\.url)) {
            endQuickLook()
        }
        // Out of view, the entries wait until the list shows (`willAppear`): making a thousand asks the disk a
        // thousand times, for a list nobody may open.
        guard isShowing else {
            entriesAreStale = true
            return
        }
        entriesAreStale = false
        // Each item's entry is kept while the item is where it was.
        var made: [UUID: ItemListEntry] = [:]
        made.reserveCapacity(shelfItems.count)
        let top = shelfItems.reversed().map { item in
            let entry =
                shelfEntries[item.id].flatMap { $0.url == item.url ? $0 : nil }
                ?? ItemListEntry(url: item.url, item: item)
            made[item.id] = entry
            return entry
        }
        shelfEntries = made
        if navigation.isAtTop {
            listingTask?.cancel()
            showEntries(ordered(top))
        }
    }

    private func reapplySort() {
        guard isShowing else {
            entriesAreStale = true
            return
        }
        if navigation.isAtTop {
            applyShelfItems()
        } else {
            showEntries(ordered(folderEntries))
        }
    }

    private func ordered(_ items: [ItemListEntry]) -> [ItemListEntry] {
        sort.ordered(
            items,
            name: \.sortName,
            kind: { entry in
                if let known = facts[entry.url]?.kind { return known }
                let folder = isFolder(entry) ?? entry.url.pathExtension.isEmpty
                let key = folder ? "/" : entry.url.pathExtension.lowercased()
                let guessed = guessedKinds[key] ?? ItemFacts.guessedKind(of: entry.url, isFolder: folder)
                guessedKinds[key] = guessed
                return guessed
            },
            byteCount: { facts[$0.url]?.byteCount })
    }

    /// Call when the list comes into view: resumes loading previews and sizes that `reset` stopped.
    func willAppear() {
        isShowing = true
        configureSubviewsIfNeeded()
        if activeBrowser == nil {
            installBrowser(keepingSelection: false)
        }
        if entriesAreStale, renameEditor == nil {
            applyShelfItems()
        }
        startLoading()
    }

    /// Call when the list goes out of view: previews and sizes stop loading until `willAppear`.
    func didDisappear() {
        isShowing = false
    }

    /// Ends a rename in progress, keeping what was typed.
    func finishRename() {
        renameEditor?.commit()
        shelfNameEditor?.commit()
    }

    /// Gives the grid or table keyboard focus.
    func focus() {
        window?.makeFirstResponder(browser.keyView)
    }

    /// Returns to the shelf's top level and ends any rename, Quick Look or pending work. Keeps the
    /// previews and sizes of shelf items, which `updateImages` keeps to about a screenful, and drops those of folder
    /// contents.
    func reset() {
        finishRename()
        endQuickLook()
        closeActions(refocusing: false)
        closeFilter(refocusing: false, reapplying: navigation.isAtTop && !needsShelfRefresh)
        cancelPendingOpen()
        for task in imageLoads.values { task.cancel() }
        for task in factsLoads.values { task.cancel() }
        imageLoads = [:]
        loadsAhead = []
        unreadableImages = []
        factsLoads = [:]
        factsOrder.restart()
        listingTask?.cancel()
        if !navigation.isAtTop || needsShelfRefresh {
            if !navigation.isAtTop {
                // Where the folder was scrolled to says nothing of the shelf's entries.
                lastVisibleIndexes = []
                folderEntries = []
            }
            navigation.returnToTop()
            // Not `setShelfItems`, which waits for a rename to end: the list must be up to date now.
            applyShelfItems()
        }
        if !images.isEmpty || !facts.isEmpty {
            let kept = Set(shelfItems.map(\.url))
            images = images.filter { kept.contains($0.key) }
            facts = facts.filter { kept.contains($0.key) }
        }
        activeBrowser?.selectedIndexes = []
    }

    #if DEBUG
        var debugPalette: CommandPaletteView? { palette?.view }

        var debugSummary: String {
            "mode=\(mode) entries=\(entries.count) visible=\(browser.visibleIndexes.count) images=\(images.count) "
                + "facts=\(facts.count) "
                + "footer=\"\(footerField.stringValue)\""
        }

        /// Each entry's image centre on screen; entries scrolled out of view are left out.
        func debugEntryCenters() -> [(name: String, center: NSPoint)] {
            entries.indices.compactMap { index in
                browser.imageFrameOnScreen(at: index).map {
                    (entries[index].url.lastPathComponent, NSPoint(x: $0.midX, y: $0.midY))
                }
            }
        }

        func debugIndex(named name: String) -> Int? {
            entries.firstIndex { $0.url.lastPathComponent == name }
        }

        /// Whether the entry named `name` shows a picture made for it, rather than one it showed while waiting.
        func debugHasPicture(named name: String) -> Bool {
            entries.first { $0.url.lastPathComponent == name }.map { images[$0.url] != nil } == true
        }

        /// Whether the entry named `name` is known to be a folder, or not, yet.
        func debugKnowsIfFolder(named name: String) -> Bool {
            entries.first { $0.url.lastPathComponent == name }.map { isFolder($0) != nil } == true
        }

        var debugCurrentFolder: URL? { navigation.current }

        func debugIsHeldBack(_ url: URL) -> Bool {
            thumbnails.isHeldBack(url)
        }

        func debugSelect(_ indexes: IndexSet) {
            browser.selectedIndexes = indexes
        }

        /// Opens the first folder entry, as a double-click would.
        func debugOpenFirstFolder() {
            guard let index = entries.firstIndex(where: { isFolder($0) == true }) else { return }
            browserDidDoubleClick(at: index)
        }

        /// Whether the entry's image is entirely on screen, not cut off by the edge of the list.
        private func debugIsFullyVisible(_ index: Int) -> Bool {
            guard let image = browser.imageFrameOnScreen(at: index), let window = browser.window else { return false }
            return window.convertToScreen(browser.convert(browser.bounds, to: nil)).contains(image)
        }

        /// Previews the list holds, and loads of them still running.
        var debugImageCounts: (held: Int, loading: Int) { (images.count, imageLoads.count) }
        var debugEntryCount: Int { entries.count }
        /// Entries on screen, once laid out as the next frame would be, that hold no image: they show an icon until one
        /// arrives.
        var debugShownWithoutImage: Int {
            browser.layoutSubtreeIfNeeded()
            return browser.visibleIndexes.count { $0 < entries.count && images[entries[$0].url] == nil }
        }
        func debugRemoveFirstItem() {
            guard let id = shelfItems.first?.id else { return }
            delegate?.itemListView(self, removeItemsWithIDs: [id])
        }
        func debugSetFilter(_ query: String) {
            configureSubviewsIfNeeded()
            filterField.stringValue = query
            filterQuery = query
            filterClearButton.isHidden = query.isEmpty
            applyFilter()
        }
        var debugVisibleCount: Int { browser.visibleIndexes.count }

        func debugScroll(to index: Int) {
            browser.scrollToEntry(at: index)
            browser.layoutSubtreeIfNeeded()
        }

        /// Scrolls to the last entry and reports whether it came fully on screen from off it; then, from the top,
        /// whether its name field can be reached for a rename, and whether revealing an entry fully on screen, away
        /// from the edges, leaves the list where it is.
        func debugCheckScrolling() -> String {
            guard let last = entries.indices.last else { return "no entries" }
            debugScroll(to: 0)
            let top = browser.visibleIndexes
            let whole = top.filter(debugIsFullyVisible)
            debugScroll(to: whole.isEmpty ? 0 : whole[whole.count / 2])
            let steady = browser.visibleIndexes == top
            debugScroll(to: last)
            let revealed = !top.contains(last) && debugIsFullyVisible(last)
            debugScroll(to: 0)
            let nameField = browser.nameField(at: last) != nil
            debugScroll(to: 0)
            return "mode=\(mode) entries=\(entries.count) revealed=\(revealed) nameField=\(nameField) steady=\(steady)"
        }
    #endif

    // MARK: Layout

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if hasConfiguredSubviews {
            updateFilterBarAppearance()
        }
    }

    private func configureSubviewsIfNeeded() {
        guard !hasConfiguredSubviews else { return }
        hasConfiguredSubviews = true
        configureSubviews()
        modeToggle.mode = mode
        renderSortButton()
        renderFilterButton()
        renderChrome()
    }

    private func updateFilterBarAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            filterBar.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            filterBar.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        }
    }

    private func configureSubviews() {
        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        backButton.isBordered = false
        backButton.contentTintColor = .secondaryLabelColor
        backButton.target = self
        backButton.action = #selector(goBack)
        backButton.toolTip = "Back"

        titleField.alignment = .center
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        filterButton.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Filter Items")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        filterButton.isBordered = false
        filterButton.imagePosition = .imageOnly
        filterButton.target = self
        filterButton.action = #selector(toggleFilterClicked)
        filterButton.toolTip = "Filter Items (⌘F)"
        renderFilterButton()

        filterBar.wantsLayer = true
        filterBar.layer?.cornerRadius = 7
        filterBar.layer?.borderWidth = 0.5
        filterBar.isHidden = true
        updateFilterBarAppearance()

        filterIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        filterIcon.contentTintColor = .secondaryLabelColor

        filterField.isBordered = false
        filterField.drawsBackground = false
        filterField.focusRingType = .none
        filterField.font = .systemFont(ofSize: 12)
        filterField.textColor = .labelColor
        filterField.placeholderString = "Filter items…"
        filterField.lineBreakMode = .byTruncatingTail
        filterField.delegate = self
        filterField.setAccessibilityLabel("Filter items")

        filterClearButton.image = NSImage(
            systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear Filter"
        )?.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        filterClearButton.isBordered = false
        filterClearButton.imagePosition = .imageOnly
        filterClearButton.contentTintColor = .tertiaryLabelColor
        filterClearButton.target = self
        filterClearButton.action = #selector(clearFilterClicked)
        filterClearButton.isHidden = true

        for subview in [filterIcon, filterField, filterClearButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            filterBar.addSubview(subview)
        }

        sortButton.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: "Sort Items")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        sortButton.isBordered = false
        sortButton.imagePosition = .imageOnly
        sortButton.target = self
        sortButton.action = #selector(showSortMenu)
        renderSortButton()

        modeToggle.onChange = { [weak self] mode in self?.modeChosen(mode) }

        collapseButton.image = NSImage(
            systemSymbolName: "chevron.up.circle.fill", accessibilityDescription: "Collapse Item List"
        )?.withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        collapseButton.isBordered = false
        collapseButton.imagePosition = .imageOnly
        collapseButton.contentTintColor = .secondaryLabelColor
        collapseButton.target = self
        collapseButton.action = #selector(collapse)
        collapseButton.toolTip = "Collapse"

        footerField.alignment = .center
        footerField.lineBreakMode = .byTruncatingTail
        footerField.font = .systemFont(ofSize: 11)
        footerField.textColor = .secondaryLabelColor

        activitySpinner.style = .spinning
        activitySpinner.controlSize = .mini
        activitySpinner.isDisplayedWhenStopped = false

        activityField.font = .systemFont(ofSize: 11, weight: .medium)
        activityField.textColor = .labelColor
        activityField.lineBreakMode = .byTruncatingTail

        stopActionButton.title = "Stop"
        stopActionButton.bezelStyle = .inline
        stopActionButton.controlSize = .mini
        stopActionButton.font = .systemFont(ofSize: 10.5, weight: .semibold)
        stopActionButton.target = self
        stopActionButton.action = #selector(stopActionClicked)
        stopActionButton.toolTip = "Stop running action (Esc)"

        activityBar.orientation = .horizontal
        activityBar.alignment = .centerY
        activityBar.spacing = 6
        activityBar.addArrangedSubview(activitySpinner)
        activityBar.addArrangedSubview(activityField)
        activityBar.addArrangedSubview(stopActionButton)
        activityBar.isHidden = true

        emptyField.alignment = .center
        emptyField.font = .systemFont(ofSize: 13, weight: .medium)
        emptyField.textColor = .secondaryLabelColor

        for subview in [backButton, titleField, filterButton, sortButton, modeToggle, collapseButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(subview)
        }
        for subview in [header, filterBar, browserContainer, footerField, activityBar, emptyField] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }

        let filterHeight = filterBar.heightAnchor.constraint(equalToConstant: 0)
        filterBarHeightConstraint = filterHeight

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),

            // The shelf's close button sits at the top left; the back button follows it.
            backButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 34),
            backButton.centerYAnchor.constraint(equalTo: collapseButton.centerYAnchor),

            titleField.centerXAnchor.constraint(equalTo: header.centerXAnchor).withPriority(.defaultLow),
            titleField.centerYAnchor.constraint(equalTo: collapseButton.centerYAnchor),
            // Gives way before the window does: the header is wider than the collapsed shelf, which the hidden list
            // still fills, and held it 13 points too wide.
            titleField.leadingAnchor.constraint(greaterThanOrEqualTo: backButton.trailingAnchor, constant: 6)
                .withPriority(.dragThatCannotResizeWindow),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: filterButton.leadingAnchor, constant: -6),

            filterButton.centerYAnchor.constraint(equalTo: collapseButton.centerYAnchor),
            filterButton.trailingAnchor.constraint(equalTo: sortButton.leadingAnchor, constant: -2),
            filterButton.widthAnchor.constraint(equalToConstant: 22),
            filterButton.heightAnchor.constraint(equalToConstant: 22),

            sortButton.centerYAnchor.constraint(equalTo: collapseButton.centerYAnchor),
            sortButton.trailingAnchor.constraint(equalTo: modeToggle.leadingAnchor, constant: -4),
            sortButton.widthAnchor.constraint(equalToConstant: 22),
            sortButton.heightAnchor.constraint(equalToConstant: 22),

            collapseButton.topAnchor.constraint(equalTo: header.topAnchor, constant: 10),
            collapseButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            modeToggle.centerYAnchor.constraint(equalTo: collapseButton.centerYAnchor),
            modeToggle.trailingAnchor.constraint(equalTo: collapseButton.leadingAnchor, constant: -6),

            filterBar.topAnchor.constraint(equalTo: header.bottomAnchor),
            filterBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            filterBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            filterHeight,

            filterIcon.leadingAnchor.constraint(equalTo: filterBar.leadingAnchor, constant: 8),
            filterIcon.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),

            filterField.leadingAnchor.constraint(equalTo: filterIcon.trailingAnchor, constant: 6),
            filterField.trailingAnchor.constraint(equalTo: filterClearButton.leadingAnchor, constant: -4),
            filterField.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),

            filterClearButton.trailingAnchor.constraint(equalTo: filterBar.trailingAnchor, constant: -6),
            filterClearButton.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            filterClearButton.widthAnchor.constraint(equalToConstant: 16),
            filterClearButton.heightAnchor.constraint(equalToConstant: 16),

            browserContainer.topAnchor.constraint(equalTo: filterBar.bottomAnchor, constant: 4),
            browserContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            browserContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            browserContainer.bottomAnchor.constraint(equalTo: footerField.topAnchor, constant: -4),

            footerField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            footerField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            footerField.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),

            activityBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            activityBar.centerYAnchor.constraint(equalTo: footerField.centerYAnchor),
            activityBar.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 14),
            activityBar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),

            emptyField.centerXAnchor.constraint(equalTo: browserContainer.centerXAnchor),
            emptyField.centerYAnchor.constraint(equalTo: browserContainer.centerYAnchor),
        ])
    }

    private func installBrowser(keepingSelection: Bool) {
        configureSubviewsIfNeeded()
        let previous = activeBrowser
        let selection = keepingSelection ? (previous?.selectedIndexes ?? []) : []
        let hadFocus = previous.map { window?.firstResponder === $0.keyView } ?? false
        finishRename()
        previous?.removeFromSuperview()
        previous?.host = nil

        let current: ItemBrowser = mode == .grid ? grid : table
        activeBrowser = current
        current.host = self
        current.translatesAutoresizingMaskIntoConstraints = false
        browserContainer.addSubview(current)
        NSLayoutConstraint.activate([
            current.topAnchor.constraint(equalTo: browserContainer.topAnchor),
            current.bottomAnchor.constraint(equalTo: browserContainer.bottomAnchor),
            current.leadingAnchor.constraint(equalTo: browserContainer.leadingAnchor),
            current.trailingAnchor.constraint(equalTo: browserContainer.trailingAnchor),
        ])
        current.reload()
        current.selectedIndexes = selection
        if hadFocus {
            focus()
        }
        // A table put back at the size it had reports nothing of what it shows: ask it now, laid out.
        if isShowing {
            current.layoutSubtreeIfNeeded()
            updateImages()
        }
    }

    // MARK: Entries

    private func showEntries(_ allEntries: [ItemListEntry]) {
        unfilteredEntries = allEntries
        displayEntries(ItemFilter.filter(allEntries, query: filterQuery, name: \.sortName))
    }

    private func applyFilter() {
        closeActions(refocusing: false)
        displayEntries(ItemFilter.filter(unfilteredEntries, query: filterQuery, name: \.sortName))
    }

    private func displayEntries(_ newEntries: [ItemListEntry]) {
        let oldEntries = entries
        let selectedIDs = Set(
            (activeBrowser?.selectedIndexes ?? []).compactMap {
                oldEntries.indices.contains($0) ? oldEntries[$0].id : nil
            })
        renameEditor?.cancel()
        // Work for entries that are no longer shown (a folder left behind) is stopped.
        let shown = Set(newEntries.map(\.url))
        unreadableImages.formIntersection(shown)
        for (url, task) in imageLoads where !shown.contains(url) {
            task.cancel()
            imageLoads[url] = nil
            loadsAhead.remove(url)
        }
        for (url, task) in factsLoads where !shown.contains(url) {
            task.cancel()
            factsLoads[url] = nil
        }
        entries = newEntries
        entryIndexes = Dictionary(newEntries.enumerated().map { ($1.url, $0) }, uniquingKeysWith: { first, _ in first })
        factsOrder.restart()
        if isShowing, let activeBrowser,
            case .updates(let removed, let inserted, let reloaded) = ListDiff.plan(
                from: oldEntries, to: newEntries, id: \.id)
        {
            activeBrowser.apply(
                removed: removed, inserted: inserted, reloaded: reloaded, expectedOldCount: oldEntries.count)
        } else {
            browser.reload()
        }
        browser.selectedIndexes = IndexSet(entries.indices.filter { selectedIDs.contains(entries[$0].id) })
        startLoading()
        renderChrome()
    }

    /// Requests thumbnails and facts (size, dimensions, ...) for entries not loaded yet, each shown as soon as it
    /// arrives. A finished load always stores something (the file icon when there is no preview, empty facts when
    /// they were unreadable), which marks that part done.
    private func startLoading() {
        // Collapsed, nobody sees previews or sizes: a large dropped folder would be scanned for nothing.
        guard isShowing else { return }
        updateImages()
        loadMoreFacts()
    }

    /// Has previews for the entries on screen and a margin around them, and lets go of the rest (`PreviewKeeping`), so
    /// that a list of thousands holds about as many as a screenful. Facts are small, and the footer adds up the sizes
    /// of all entries, so those are kept.
    ///
    /// Just after a reload the browser can't say what it shows, and says so later: until then previews are only added,
    /// around what it last showed, since those on screen are probably still there. Dropping them then left the
    /// tiles on screen showing icons until their previews were made again.
    private func updateImages() {
        guard isShowing else { return }
        let current = browser.knowsVisibleEntries ? browser.visibleIndexes : IndexSet()
        let knowsWhatIsShown = !current.isEmpty || entries.isEmpty
        if knowsWhatIsShown {
            lastVisibleIndexes = current
        }
        let plan = PreviewKeeping.plan(
            wanted: PreviewKeeping.wanted(visible: lastVisibleIndexes, count: entries.count).map { entries[$0].url },
            held: Set(images.keys).union(unreadableImages), loading: Set(imageLoads.keys))
        let onScreen = Set(lastVisibleIndexes.compactMap { entries.indices.contains($0) ? entries[$0].url : nil })
        // A load that started off screen moves up in `VolumeReads` in place, keeping any Quick Look work already started.
        let load = plan.load
        for url in loadsAhead.intersection(onScreen) where imageLoads[url] != nil {
            loadsAhead.remove(url)
            thumbnails.promote(url)
        }
        if knowsWhatIsShown {
            for url in plan.stop {
                imageLoads.removeValue(forKey: url)?.cancel()
                loadsAhead.remove(url)
            }
            for url in plan.drop {
                images[url] = nil
                unreadableImages.remove(url)
            }
        }
        let scale = scale
        for url in load {
            let isOnScreen = onScreen.contains(url)
            if !isOnScreen { loadsAhead.insert(url) }
            // Each waits as long as its file's volume doesn't answer, showing what `image(for:)` has meanwhile.
            imageLoads[url] = Task { [weak self, thumbnails] in
                let picture = await thumbnails.load(
                    url, side: Self.thumbnailSide, scale: scale, urgency: isOnScreen ? .now : .ahead)
                guard let self, let picture, !Task.isCancelled else { return }
                imageLoads[url] = nil
                loadsAhead.remove(url)
                if picture.isStandIn {
                    unreadableImages.insert(url)
                } else {
                    unreadableImages.remove(url)
                    images[url] = (picture.image, picture.isPreview)
                }
                refresh(url)
            }
        }
    }

    /// Starts reading facts for more entries, a few at a time, rows on screen first (`factsOrder`). Facts can wait long
    /// for a turn: queued all at once, a folder of thousands would hold up the rows the user scrolls to, and every
    /// other list. One list keeps the lane busy, and several take turns.
    private func loadMoreFacts() {
        // Called on every scroll: nothing to work out once every entry was handed out, or while the list reads all it
        // may, or before the browser knows what it shows.
        guard isShowing, factsOrder.hasMore(of: entries.count),
            factsLoads.count < factsOrder.limit + factsOrder.keptForScreen, browser.knowsVisibleEntries
        else { return }
        let picked = factsOrder.take(
            of: entries.count, visible: browser.visibleIndexes,
            loading: factsLoads.keys.compactMap { entryIndexes[$0] },
            where: needsFacts)
        for index in picked {
            let url = entries[index].url
            factsLoads[url] = Task { [weak self] in
                // Read on a lane of its own: items on a volume that stops responding hold that lane's threads,
                // not the few Swift concurrency shares. Cancelling the load stops a folder scan early.
                let found = try? await BlockingIO.itemFacts.run { try ItemFacts.read(url, cancellation: $0) }
                guard let self, !Task.isCancelled else { return }
                factsLoads[url] = nil
                facts[url] = found ?? ItemFacts()
                refresh(url)
                renderFooter()
                loadMoreFacts()
                // Once every entry's size is known, settle a Size-sorted list into its final order (never mid-rename
                // or mid-drag).
                if sort == .size, factsLoads.isEmpty, !factsOrder.hasMore(of: entries.count),
                    renameEditor == nil, draggedEntries.isEmpty, palette == nil
                {
                    let reordered = ordered(unfilteredEntries)
                    if reordered.map(\.id) != unfilteredEntries.map(\.id) {
                        showEntries(reordered)
                    }
                }
            }
        }
    }

    private func needsFacts(_ index: Int) -> Bool {
        let url = entries[index].url
        return facts[url] == nil && factsLoads[url] == nil && entryIndexes[url] == index
    }

    private func refresh(_ url: URL) {
        if let index = entryIndexes[url] {
            browser.refresh(at: [index])
        }
    }

    private var selectedEntries: [ItemListEntry] {
        (activeBrowser?.selectedIndexes ?? []).compactMap { entries.indices.contains($0) ? entries[$0] : nil }
    }

    // MARK: Folders

    private func enter(_ folder: URL) {
        cancelPendingOpen()
        finishRename()
        closeFilter(refocusing: false, reapplying: false)
        // A preview of what was listed would outlive it: the folder's entries arrive later.
        endQuickLook()
        navigation.enter(folder)
        lastVisibleIndexes = []
        listOpenFolder(selecting: nil, clearingFirst: true)
    }

    @objc private func goBack() {
        cancelPendingOpen()
        guard !navigation.isAtTop else { return }
        finishRename()
        closeFilter(refocusing: false, reapplying: false)
        endQuickLook()
        guard let leaving = navigation.goBack() else { return }
        lastVisibleIndexes = []
        if !navigation.isAtTop {
            listOpenFolder(selecting: leaving, clearingFirst: true)
        } else {
            folderEntries = []
            applyShelfItems()
            select(leaving)
        }
    }

    /// Lists the open folder again in place, after some of its contents were moved away.
    private func reloadCurrentFolder() {
        listOpenFolder(selecting: nil, clearingFirst: false)
    }

    /// Lists the open folder off the main thread. When `clearingFirst`, the list empties and shows "Loading…"
    /// meanwhile. `navigation` alone decides whether the result is still wanted: only the latest listing of the
    /// open folder is shown, so a superseded one can't show stale contents or leave "Loading…" behind.
    /// Cancelling a superseded listing only skips it if it hasn't started: one stuck on an unresponsive network
    /// volume holds a `BlockingIO.fileSystem` slot until the volume answers.
    private func listOpenFolder(selecting child: URL?, clearingFirst: Bool) {
        guard let listing = navigation.startListing(showingLoading: clearingFirst) else { return }
        if clearingFirst {
            showEntries([])
        }
        let folder = listing.folder
        listingTask?.cancel()
        listingTask = Task { [weak self] in
            let listed: Result<[ItemListEntry], any Error>
            do {
                listed = .success(
                    try await BlockingIO.fileSystem.run {
                        try FolderContents.children(of: folder).map(ItemListEntry.listed)
                    })
            } catch {
                listed = .failure(error)
            }
            guard let self, navigation.finishListing(listing) else { return }
            switch listed {
            case .success(let children):
                folderEntries = children
                showEntries(ordered(children))
                if let child {
                    select(child)
                }
            case .failure(let error):
                folderEntries = []
                Log.shelf.error("Could not list folder: \(error.logCode, privacy: .public)")
                showEntries([])
                flashStatus("This folder can't be opened.")
            }
        }
    }

    /// Selects and scrolls to the shelf items with these IDs and says why, for example after the same item
    /// was dropped again.
    func reveal(itemIDs: Set<UUID>, saying message: String) {
        // A repeat of a link still loading has nothing to point at; the selection stays as it is.
        if navigation.isAtTop, !itemIDs.isEmpty {
            var indexes = IndexSet(entries.indices.filter { entries[$0].item.map { itemIDs.contains($0.id) } == true })
            if indexes.isEmpty, ItemFilter.isActive(filterQuery) {
                closeFilter(refocusing: false)
                indexes = IndexSet(entries.indices.filter { entries[$0].item.map { itemIDs.contains($0.id) } == true })
            }
            browser.selectedIndexes = indexes
            if let first = indexes.first {
                browser.scrollToEntry(at: first)
            }
        }
        flashStatus(message, isError: false)
    }

    private func select(_ url: URL) {
        let target = Duplicates.comparablePath(of: url)
        guard let index = entries.firstIndex(where: { Duplicates.comparablePath(of: $0.url) == target }) else {
            return
        }
        browser.selectedIndexes = [index]
    }

    // MARK: Chrome

    private func renderChrome() {
        guard hasConfiguredSubviews else { return }
        backButton.isHidden = navigation.isAtTop
        guard shelfNameEditor == nil else { return renderBody() }
        if let folder = navigation.current {
            titleField.stringValue = displayName(for: folder)
            titleField.toolTip = folder.path
        } else {
            titleField.stringValue = shelfTitle
            titleField.toolTip = nil
        }
        renderBody()
    }

    private var shelfTitle: String { shelfName ?? "Shelf" }

    /// The shelf's name, shown at the top of the list in place of "Shelf".
    var shelfName: String? {
        didSet { if shelfName != oldValue { renderChrome() } }
    }

    private var shelfNameEditor: RenameEditor?

    /// Edits the shelf's name in the header. Only at the top of the list, where the header shows it.
    /// - Returns: Whether editing began.
    @discardableResult
    func beginRenamingShelf(onCommit: @escaping (String) -> Void) -> Bool {
        guard navigation.isAtTop, shelfNameEditor == nil else { return false }
        finishRename()
        let editor = RenameEditor(
            field: titleField, text: shelfName ?? "", displayName: shelfTitle, onCommit: onCommit,
            onFinish: { [weak self] in
                self?.shelfNameEditor = nil
                self?.renderChrome()
            })
        shelfNameEditor = editor
        editor.begin()
        return shelfNameEditor != nil
    }

    private func renderBody() {
        if navigation.isLoading {
            emptyField.stringValue = "Loading…"
        } else if entries.isEmpty {
            if ItemFilter.isActive(filterQuery) {
                emptyField.stringValue = "No Matching Items"
            } else {
                emptyField.stringValue = navigation.isAtTop ? "No Items" : "Empty Folder"
            }
        }
        emptyField.isHidden = !entries.isEmpty && !navigation.isLoading
        renderFooter()
    }

    private func renderFooter() {
        guard hasConfiguredSubviews else { return }
        if let activityMessage {
            footerField.isHidden = true
            activityBar.isHidden = false
            activityField.stringValue = activityMessage
            activitySpinner.startAnimation(nil)
            stopActionButton.isEnabled = !activityMessage.hasPrefix("Stopping")
            return
        }
        activitySpinner.stopAnimation(nil)
        activityBar.isHidden = true
        footerField.isHidden = false
        if let statusMessage {
            footerField.stringValue = statusMessage
            footerField.textColor = statusIsError ? .systemRed : .labelColor
            return
        }
        footerField.textColor = .secondaryLabelColor
        if isReceiving {
            footerField.stringValue = "Adding…"
            return
        }
        let selection = selectedEntries
        let counted = selection.isEmpty ? entries : selection
        var parts: [String] = []
        if selection.isEmpty {
            if ItemFilter.isActive(filterQuery) {
                parts.append("\(entries.count) of \(unfilteredEntries.count) items")
            } else {
                parts.append(entries.count == 1 ? "1 item" : "\(entries.count) items")
            }
        } else {
            parts.append("\(selection.count) of \(entries.count) selected")
        }
        let knownSizes = counted.compactMap { facts[$0.url]?.byteCount }
        if !counted.isEmpty, knownSizes.count == counted.count {
            parts.append(Self.byteFormatter.string(fromByteCount: knownSizes.reduce(0, +)))
        }
        footerField.stringValue = parts.joined(separator: " · ")
    }

    /// Shows a short message in the footer, such as why a rename was refused.
    private func flashStatus(_ message: String, isError: Bool = true) {
        statusMessage = message
        statusIsError = isError
        renderFooter()
        statusResetTask?.cancel()
        statusResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled else { return }
            statusMessage = nil
            renderFooter()
        }
    }

    private func modeChosen(_ chosen: ItemListMode) {
        mode = chosen
        delegate?.itemListView(self, didSwitchTo: chosen)
    }

    /// Opens the inline filter bar (⌘F) and focuses its text field.
    func openFilter() {
        guard renameEditor == nil, shelfNameEditor == nil else { return }
        configureSubviewsIfNeeded()
        closeActions(refocusing: false)
        if !isFilterOpen {
            isFilterOpen = true
            filterBar.isHidden = false
            filterBarHeightConstraint?.constant = 28
            renderFilterButton()
        }
        window?.makeKey()
        window?.makeFirstResponder(filterField)
        if !filterField.stringValue.isEmpty {
            filterField.currentEditor()?.selectAll(nil)
        }
    }

    /// Closes and clears the inline filter bar. Pass `reapplying: false` when the caller is about to replace `entries`.
    func closeFilter(refocusing: Bool, reapplying: Bool = true) {
        let hadActiveQuery = ItemFilter.isActive(filterQuery)
        let wasOpen = isFilterOpen
        isFilterOpen = false
        filterQuery = ""
        if hasConfiguredSubviews {
            filterField.stringValue = ""
            filterClearButton.isHidden = true
            filterBar.isHidden = true
            filterBarHeightConstraint?.constant = 0
            renderFilterButton()
        }
        if reapplying, hadActiveQuery {
            applyFilter()
        }
        if wasOpen, refocusing {
            focus()
        }
    }

    private func renderFilterButton() {
        guard hasConfiguredSubviews else { return }
        filterButton.contentTintColor = isFilterOpen ? .controlAccentColor : .secondaryLabelColor
    }

    @objc private func toggleFilterClicked() {
        if isFilterOpen {
            closeFilter(refocusing: true)
        } else {
            openFilter()
        }
    }

    @objc private func clearFilterClicked() {
        filterField.stringValue = ""
        filterQuery = ""
        filterClearButton.isHidden = true
        applyFilter()
        window?.makeFirstResponder(filterField)
    }

    private func renderSortButton() {
        guard hasConfiguredSubviews else { return }
        sortButton.contentTintColor = sort == .added ? .secondaryLabelColor : .controlAccentColor
        sortButton.toolTip = "Sort by \(sort.title)"
        sortButton.setAccessibilityValue(sort.title)
    }

    @objc private func showSortMenu() {
        let menu = NSMenu()
        for option in ItemSort.allCases {
            let item = ActionMenuItem(option.title) { [weak self] in
                guard let self, option != sort else { return }
                sort = option
                delegate?.itemListView(self, didSwitchSortTo: option)
            }
            item.state = option == sort ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sortButton.bounds.minY - 4), in: sortButton)
    }

    @objc private func collapse() {
        delegate?.itemListViewDidRequestCollapse(self)
    }

    @objc private func stopActionClicked() {
        _ = delegate?.itemListViewStopAction(self)
    }

    // MARK: Actions

    @objc func quickLookSelection(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
            returnKeyboardToList()
        } else {
            // Holdall stays in the background (the shelf is a non-activating panel). Quick Look's own panel
            // activates its app to become key, which a background app can't do, so the keyboard ended up
            // nowhere. As a non-activating panel it takes the keyboard like the shelf does, and passes on
            // the keys it doesn't use (`previewPanel(_:handle:)`).
            panel.styleMask.insert(.nonactivatingPanel)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    @objc func openSelection(_ sender: Any?) {
        let selection = selectedEntries
        guard selection.count == 1, let entry = selection.first else {
            let reachable = selection.filter { !thumbnails.isHeldBack($0.url) }
            reachable.forEach { NSWorkspace.shared.open($0.url) }
            if reachable.count < selection.count {
                NSSound.beep()
                flashStatus("The disk some items are on isn't answering.")
            }
            return
        }
        switch isFolder(entry) {
        case true?:
            enter(entry.url)
        case false?:
            guard !thumbnails.isHeldBack(entry.url) else {
                NSSound.beep()
                flashStatus("The disk it's on isn't answering.")
                return
            }
            NSWorkspace.shared.open(entry.url)
        case nil:
            // Not known yet: asking the disk could wait on a volume that doesn't answer, so it is asked off the main
            // thread. Opened once it answers, unless the list moved on meanwhile.
            // Given up once its volume is found not to answer, or when the selection or the list changes: opening it
            // minutes later, once the volume answers, would surprise.
            cancelPendingOpen()
            let id = UUID()
            let task = Task { [weak self, thumbnails] in
                let look = await thumbnails.look(of: entry.url)
                guard let self, !Task.isCancelled, pendingOpen?.id == id else { return }
                pendingOpen = nil
                guard let look else {
                    NSSound.beep()
                    flashStatus("This item can't be opened right now.")
                    return
                }
                if look.isFolder {
                    enter(entry.url)
                } else {
                    NSWorkspace.shared.open(entry.url)
                }
            }
            pendingOpen = (id, task)
            // A read only waiting its turn goes on; one whose volume stopped answering is given up.
            Task { [weak self] in
                while true {
                    try? await Task.sleep(for: Self.openPatience)
                    guard let self, pendingOpen?.id == id else { return }
                    if thumbnails.isHeldBack(entry.url) {
                        cancelPendingOpen()
                        flashStatus("The disk it's on isn't answering.")
                        return
                    }
                }
            }
        }
    }

    /// How long an open waits to learn whether its entry is a folder.
    private static let openPatience: Duration = .seconds(5)

    private func cancelPendingOpen() {
        pendingOpen?.task.cancel()
        pendingOpen = nil
    }

    /// Whether the entry is a folder the list opens, once known: a shelf item's is read with its picture.
    func isFolder(_ entry: ItemListEntry) -> Bool? {
        entry.isFolder ?? thumbnails.knownLook(of: entry.url)?.isFolder
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    @objc func revealSelection(_ sender: Any?) {
        let urls = selectedEntries.map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc func copy(_ sender: Any?) {
        let urls = selectedEntries.map { $0.url as NSURL }
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls)
    }

    @objc func removeSelection(_ sender: Any?) {
        // A rename in progress holds back list updates (`setShelfItems`): finish it so the removal shows.
        finishRename()
        let ids = Set(selectedEntries.compactMap(\.item?.id))
        guard !ids.isEmpty, navigation.isAtTop else {
            NSSound.beep()
            return
        }
        delegate?.itemListView(self, removeItemsWithIDs: ids)
    }

    @objc func moveSelectionToNewShelf(_ sender: Any?) {
        finishRename()
        let ids = Set(selectedEntries.compactMap(\.item?.id))
        guard !ids.isEmpty, navigation.isAtTop else {
            NSSound.beep()
            return
        }
        delegate?.itemListView(self, moveItemsToNewShelf: ids)
    }

    @objc func renameSelection(_ sender: Any?) {
        let selection = browser.selectedIndexes
        guard selection.count == 1, let index = selection.first, entries[index].canRename,
            let item = entries[index].item, let field = browser.nameField(at: index)
        else {
            NSSound.beep()
            if selectedEntries.count == 1, selectedEntries.first?.canRename == false {
                flashStatus("Only items Holdall created can be renamed.")
            }
            return
        }
        finishRename()
        let editor = RenameEditor(
            field: field, fileName: item.url.lastPathComponent, displayName: displayName(for: item.url),
            onCommit: { [weak self] name in self?.rename(item, to: name) },
            onFinish: { [weak self] in
                guard let self else { return }
                renameEditor = nil
                renamingEntryID = nil
                if needsShelfRefresh {
                    // Not right away: a rename can end inside the grid's own layout (a recycled tile).
                    Task { @MainActor [weak self] in
                        guard let self, needsShelfRefresh, renameEditor == nil else { return }
                        applyShelfItems()
                    }
                }
                focus()
            }
        )
        renameEditor = editor
        renamingEntryID = entries[index].id
        editor.begin()
    }

    private func rename(_ item: ShelfItem, to name: String) {
        do {
            try delegate?.itemListView(self, renameItemWithID: item.id, to: name)
        } catch let failure as FileRename.Failure {
            NSSound.beep()
            flashStatus(failure.message)
        } catch {
            NSSound.beep()
            Log.shelf.error("Rename failed: \(error.logCode, privacy: .public)")
            flashStatus("The item couldn't be renamed.")
        }
    }

    // MARK: Actions (ADR 0021)

    /// The actions this list runs itself; the rest go to the delegate.
    private static let ownActions: Set<ShelfAction> = [
        .open, .quickLook, .showInFinder, .rename, .moveToNewShelf, .removeFromShelf,
    ]

    /// Opens the command palette for the selection, or for every entry when nothing is selected.
    func showActions() {
        guard renameEditor == nil, palette == nil else { return }
        let targets = selectedEntries.isEmpty ? entries : selectedEntries
        guard !targets.isEmpty, let choices = delegate?.itemListView(self, actionChoicesFor: targets) else {
            NSSound.beep()
            return
        }
        endQuickLook()
        let view = CommandPaletteView()
        view.onRun = { [weak self] action in self?.runFromPalette(action) }
        view.onClose = { [weak self] in self?.closeActions() }
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: browserContainer.topAnchor, constant: 4),
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            view.bottomAnchor.constraint(equalTo: browserContainer.bottomAnchor, constant: -4),
        ])
        palette = (view, targets)
        let subject = targets.count == 1 ? "“\(displayName(for: targets[0].url))”" : "\(targets.count) items"
        view.show(choices, for: subject)
        view.animateIn()
        view.focus()
    }

    /// Closes the palette, if open. `refocusing`: the keyboard goes back to the list, which stays open; not when the
    /// list itself is going (`reset`).
    func closeActions(refocusing: Bool = true) {
        guard let palette else { return }
        self.palette = nil
        palette.view.removeFromSuperview()
        if refocusing { focus() }
    }

    var isShowingActions: Bool { palette != nil }

    private func runFromPalette(_ action: ShelfAction) {
        guard let targets = palette?.entries else { return }
        closeActions()
        run(action, on: targets)
    }

    private func run(_ action: ShelfAction, on targets: [ItemListEntry]) {
        guard Self.ownActions.contains(action) else {
            delegate?.itemListView(self, run: action, on: targets)
            return
        }
        // The list's own act on the selection: with none, the palette was for every entry.
        if selectedEntries.isEmpty {
            browser.selectedIndexes = IndexSet(
                targets.compactMap { target in entries.firstIndex { $0.id == target.id } })
        }
        switch action {
        case .open: openSelection(nil)
        case .quickLook: quickLookSelection(nil)
        case .showInFinder: revealSelection(nil)
        case .rename: renameSelection(nil)
        case .moveToNewShelf: moveSelectionToNewShelf(nil)
        case .removeFromShelf: removeSelection(nil)
        default: break
        }
    }

    /// An "Actions" submenu for the item menu: the actions the list doesn't list already.
    private func actionsMenu(for selection: [ItemListEntry]) -> NSMenuItem? {
        let choices = (delegate?.itemListView(self, actionChoicesFor: selection) ?? [])
            .filter { !Self.ownActions.contains($0.action) }
        guard !choices.isEmpty else { return nil }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for choice in choices {
            let item = ActionMenuItem(choice.title, enabled: choice.isEnabled) { [weak self] in
                self?.run(choice.action, on: selection)
            }
            item.toolTip = choice.refusal
            submenu.addItem(item)
        }
        let parent = NSMenuItem(title: "Actions", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    /// Shows what a running action is doing in the footer; `nil` once it ended.
    func setActivity(_ message: String?) {
        activityMessage = message
        renderFooter()
    }

    /// Shows how an action went.
    func showReport(_ message: String, isError: Bool) {
        flashStatus(message, isError: isError)
    }

    // MARK: Quick Look

    private var controlsQuickLook: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.dataSource === self
    }

    private func endQuickLook() {
        guard controlsQuickLook, let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        panel.orderOut(nil)
        returnKeyboardToList()
    }

    /// The preview had the keyboard; when it goes, the list takes it back so keys keep working without a click.
    private func returnKeyboardToList() {
        guard window?.isVisible == true else { return }
        window?.makeKey()
        focus()
    }

    /// What Quick Look shows: the selection, or everything when nothing is selected.
    private var previewEntries: [ItemListEntry] {
        let selection = selectedEntries
        return selection.isEmpty ? entries : selection
    }

    // Quick Look declares these on NSObject without isolation; it calls them on the main thread.

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
            panel.reloadData()
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
}

// MARK: - Browser host

extension ItemListView: ItemBrowserHost {
    func displayName(for url: URL) -> String {
        thumbnails.displayName(for: url)
    }

    func image(for entry: ItemListEntry) -> (image: NSImage, isPreview: Bool) {
        if let made = images[entry.url] { return made }
        let shown = thumbnails.image(
            for: entry.url, side: Self.thumbnailSide, scale: scale, isFolder: entry.isFolder)
        return (shown.image, shown.isPreview)
    }

    func summary(for entry: ItemListEntry) -> String {
        facts[entry.url]?.summary ?? ""
    }

    func detail(for entry: ItemListEntry) -> String {
        // The kind read with the other facts, off the main thread; until then, the one its name says.
        // Not known yet whether it's a folder, an item without an extension is taken for one, as its icon is.
        let folder = isFolder(entry) ?? entry.url.pathExtension.isEmpty
        let key = folder ? "/" : entry.url.pathExtension.lowercased()
        let guessed = guessedKinds[key] ?? ItemFacts.guessedKind(of: entry.url, isFolder: folder)
        guessedKinds[key] = guessed
        return (facts[entry.url] ?? ItemFacts()).detail(kind: guessed)
    }

    func browserVisibleEntriesDidChange() {
        updateImages()
        loadMoreFacts()
    }

    func browserSelectionDidChange() {
        cancelPendingOpen()
        // A click in the list while the palette is open: the palette was for what was selected before.
        closeActions()
        renderFooter()
        if controlsQuickLook {
            QLPreviewPanel.shared()?.reloadData()
        }
    }

    func browserDidDoubleClick(at index: Int) {
        guard entries.indices.contains(index) else { return }
        browser.selectedIndexes = [index]
        openSelection(nil)
    }

    func browserHandleKey(_ event: NSEvent) -> Bool {
        guard renameEditor == nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (Int(event.keyCode), modifiers) {
        case (49, []):  // Space
            quickLookSelection(nil)
        case (36, []), (76, []):  // Return, Enter
            renameSelection(nil)
        case (51, []), (51, .command), (117, []):  // Delete, Command-Delete, Forward Delete
            removeSelection(nil)
        case (53, []):  // Escape: action → preview → filter → selection → folder → collapse
            if delegate?.itemListViewStopAction(self) == true {
                return true
            } else if controlsQuickLook, QLPreviewPanel.shared()?.isVisible == true {
                endQuickLook()
            } else if isFilterOpen {
                closeFilter(refocusing: true)
            } else if !browser.selectedIndexes.isEmpty {
                browser.selectedIndexes = []
            } else {
                navigation.isAtTop ? collapse() : goBack()
            }
        case (125, .command):  // Command-Down
            openSelection(nil)
        case (126, .command):  // Command-Up
            goBack()
        default:
            guard modifiers == .command else { return false }
            switch key {
            case "a": browser.selectedIndexes = IndexSet(entries.indices)
            case "f": openFilter()
            case "o": openSelection(nil)
            case "r": revealSelection(nil)
            case "c": copy(nil)
            case "[": goBack()
            default: return false
            }
        }
        return true
    }

    func browserMenu(forSelection indexes: IndexSet) -> NSMenu? {
        let selection = indexes.compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        guard !selection.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add("Open", #selector(openSelection(_:)))
        add("Quick Look", #selector(quickLookSelection(_:)))
        add("Show in Finder", #selector(revealSelection(_:)))
        menu.addItem(.separator())
        add("Rename", #selector(renameSelection(_:)), enabled: selection.count == 1 && selection[0].canRename)
        add("Copy", #selector(copy(_:)))
        if let actions = actionsMenu(for: selection) {
            menu.addItem(.separator())
            menu.addItem(actions)
        }
        if navigation.isAtTop {
            menu.addItem(.separator())
            add(
                "Move to New Shelf", #selector(moveSelectionToNewShelf(_:)),
                enabled: selection.allSatisfy(\.canRemove))
            add("Remove from Shelf", #selector(removeSelection(_:)), enabled: selection.allSatisfy(\.canRemove))
        }
        return menu
    }

    func browserDraggingBegan(indexes: IndexSet) {
        draggedEntries = indexes.compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        // Dragging the item being renamed: the drag already carries its current path, so renaming the file now
        // would leave the drag pointing nowhere. Renaming another item finishes normally.
        if draggedEntries.contains(where: { $0.id == renamingEntryID }) {
            renameEditor?.cancel()
        } else {
            finishRename()
        }
    }

    func browserDraggingEnded(operation: NSDragOperation) {
        let dragged = draggedEntries
        draggedEntries = []
        // Items moved or trashed elsewhere are gone from their old location.
        guard operation.contains(.move) || operation.contains(.delete) else { return }
        let ids = Set(dragged.compactMap(\.item?.id))
        if !ids.isEmpty {
            delegate?.itemListView(self, didDragOutItemsWithIDs: ids, operation: operation)
        }
        if dragged.contains(where: { $0.item == nil }) {
            reloadCurrentFolder()
        }
    }
}

// MARK: - Quick Look data source

/// Quick Look's protocols predate Swift concurrency; it calls them on the main thread, which
/// `@preconcurrency` checks at run time.
extension ItemListView: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewEntries.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let previews = previewEntries
        return previews.indices.contains(index) ? previews[index].url as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // After a click in the panel, key presses Quick Look passes on act on the list, as in Finder.
        guard let event, event.type == .keyDown else { return false }
        browser.keyView.keyDown(with: event)
        return true
    }

    /// Closed with its close button rather than from the list.
    func windowWillClose(_ notification: Notification) {
        returnKeyboardToList()
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let url = (item as? NSURL) as URL?, let index = entries.firstIndex(where: { $0.url == url }) else {
            return .zero
        }
        return browser.imageFrameOnScreen(at: index) ?? .zero
    }
}

extension ItemListView: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === filterField else { return }
        filterQuery = filterField.stringValue
        filterClearButton.isHidden = filterQuery.isEmpty
        applyFilter()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === filterField else { return false }
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            closeFilter(refocusing: true)
            return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)):
            focus()
            if selectedEntries.isEmpty, !entries.isEmpty {
                browser.selectedIndexes = [0]
            }
            return true
        default:
            return false
        }
    }
}

private extension FileRename.Failure {
    var message: String {
        switch self {
        case .empty: "A name can't be empty."
        case .reserved, .hidden: "Names can't start with a period."
        case .invalidCharacter: "Names can't contain “/” or “:”."
        case .tooLong: "That name is too long."
        case .notOwned: "Only items Holdall created can be renamed."
        case .nameTaken: "That name is already taken."
        }
    }
}

/// Grid and list buttons in the header's borderless style: the current mode sits on a soft rounded
/// background, the other is dimmed.
private final class ModeToggle: NSView {
    var mode: ItemListMode = .grid {
        didSet { render() }
    }
    var onChange: ((ItemListMode) -> Void)?

    private let gridButton = NSButton()
    private let listButton = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let stack = NSStackView(views: [gridButton, listButton])
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        for (button, symbol, label) in [
            (gridButton, "square.grid.2x2", "Grid"), (listButton, "list.bullet", "List"),
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Show as \(label)")?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.toolTip = "Show as \(label)"
            button.target = self
            button.action = #selector(buttonClicked(_:))
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            button.layer?.cornerCurve = .continuous
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 26),
                button.heightAnchor.constraint(equalToConstant: 22),
            ])
        }
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render()
    }

    @objc private func buttonClicked(_ sender: NSButton) {
        let chosen: ItemListMode = sender === gridButton ? .grid : .list
        guard chosen != mode else { return }
        onChange?(chosen)
    }

    private func render() {
        for (button, buttonMode) in [(gridButton, ItemListMode.grid), (listButton, .list)] {
            let isCurrent = buttonMode == mode
            button.contentTintColor = isCurrent ? .labelColor : .secondaryLabelColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                button.layer?.backgroundColor =
                    isCurrent ? NSColor.labelColor.withAlphaComponent(0.14).cgColor : nil
            }
            button.setAccessibilityValue(isCurrent ? "selected" : nil)
        }
    }
}

/// A label that lets clicks through, so the shelf can be moved by dragging the header or footer, except while it is
/// being edited.
private final class PassthroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { isEditable ? super.hitTest(point) : nil }
}

extension NSLayoutConstraint {
    fileprivate func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
