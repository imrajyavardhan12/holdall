import AppKit
import ShelfCore

/// A drop target over each display's notch (ADR 0015): an invisible panel exactly over the notch, where nothing can be
/// clicked, that grows into a drop zone while a drag is over it. A drop opens a shelf just below, holding what was
/// dropped.
@MainActor
final class NotchDropTarget {
    /// Called with what was dropped and where the shelf it opens should be centred.
    var onDrop: ((DroppedContent, CGPoint) -> Void)?

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            rebuild()
        }
    }

    private var panels: [NotchDropPanel] = []
    private var screenObserver: NSObjectProtocol?

    init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
    }

    #if DEBUG
        var debugPanels: [NotchDropPanel] { panels }
    #endif

    /// A drag that carries content, in another app, is at `point`. Resting a moment just under a notch opens its zone
    /// (`NotchApproach`), so it can be dropped on below the menu bar: a drag that reaches the menu bar makes macOS show
    /// Mission Control.
    func dragMoved(to point: CGPoint) {
        panels.forEach { $0.dragMoved(to: point) }
    }

    func dragEnded() {
        panels.forEach { $0.dragEnded() }
    }

    /// One panel per display with a notch: displays come and go, and a lid closes. The system also reports a change
    /// when only the menu bar does (another app comes to the front, as it does when a drag starts there), so panels
    /// are kept while their notches stay where they are: one made again would lose the drag over it.
    private func rebuild() {
        let wanted: [(notch: CGRect, screen: CGRect)] =
            isEnabled
            ? NSScreen.screens.compactMap { screen in
                NotchGeometry.notch(
                    screenFrame: screen.frame, topInset: screen.safeAreaInsets.top,
                    leftArea: screen.auxiliaryTopLeftArea, rightArea: screen.auxiliaryTopRightArea
                ).map { ($0, screen.frame) }
            } : []
        let current = panels.map { ($0.notch, $0.screenFrame) }
        guard !wanted.elementsEqual(current, by: { $0.notch == $1.0 && $0.screen == $1.1 }) else { return }
        panels.forEach { $0.orderOut(nil) }
        panels = wanted.map { notch, screen in
            let panel = NotchDropPanel(notch: notch, screenFrame: screen)
            panel.onDrop = { [weak self] content, center in self?.onDrop?(content, center) }
            panel.orderFrontRegardless()
            return panel
        }
        let notches = panels.map {
            "\(Int($0.notch.minX)),\(Int($0.notch.minY)) \(Int($0.notch.width))x\(Int($0.notch.height))"
        }
        Log.shelf.notice(
            "Notch drop targets: \(notches.isEmpty ? "none" : notches.joined(separator: "; "), privacy: .public)")
    }
}

/// The panel over one notch. Non-activating and never key: it only takes drops.
final class NotchDropPanel: NSPanel {
    let notch: CGRect
    let screenFrame: CGRect
    /// The zone it grows into while a drag is over it.
    let zone: CGRect
    var onDrop: ((DroppedContent, CGPoint) -> Void)?
    private let dropView: NotchDropView

    init(notch: CGRect, screenFrame: CGRect) {
        self.notch = notch
        self.screenFrame = screenFrame
        zone = NotchGeometry.dropZone(below: notch, on: screenFrame)
        approach = NotchApproach(notch: notch, zone: zone)
        dropView = NotchDropView(frame: NSRect(origin: .zero, size: notch.size), notchHeight: notch.height)
        super.init(contentRect: notch, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Above the menu bar, on every Space and over full-screen apps, as the notch is.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        // Only a drag can use it: to VoiceOver it would be an unnamed, empty window.
        setAccessibilityElement(false)
        // Drawn clear, it would let the pointer through; it must be there for a drag to reach it.
        ignoresMouseEvents = false
        animationBehavior = .none
        contentView = dropView
        dropView.panel = self
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Whether it is open, or opening; it draws the zone until it has shrunk back.
    private var isOpen = false
    /// Open while a drag elsewhere has rested under the notch (`approach`), or one is over the panel itself.
    private var approach: NotchApproach
    private var hasDragInside = false
    /// Ticks `approach` once a drag waiting under the notch has rested long enough: a resting pointer sends no events.
    private var restTask: Task<Void, Never>?

    func dragMoved(to point: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        _ = approach.move(to: point, at: now)
        restTask?.cancel()
        restTask = nil
        if let since = approach.waitingSince, !approach.isOpen {
            let remaining = max(0, since + NotchApproach.restDuration - now)
            restTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                guard let self, !Task.isCancelled else { return }
                _ = approach.tick(at: ProcessInfo.processInfo.systemUptime)
                updateOpen()
            }
        }
        updateOpen()
    }

    func dragEnded() {
        restTask?.cancel()
        restTask = nil
        approach.end()
        updateOpen()
    }

    func setDragInside(_ inside: Bool) {
        hasDragInside = inside
        dropView.isTargeted = inside
        updateOpen()
    }

    private func updateOpen() {
        setOpen(approach.isOpen || hasDragInside)
    }

    /// Grows into the drop zone, or shrinks back over the notch. The zone is drawn all the way, and stops being drawn
    /// once it is back over the notch, unless a drag came back in meanwhile.
    func setOpen(_ open: Bool) {
        guard isOpen != open else { return }
        isOpen = open
        Log.shelf.notice("Notch zone \(open ? "open" : "closed", privacy: .public)")
        if open {
            Haptics.align()
            dropView.isOpen = true
            // A soft shadow below the open zone; none under the notch.
            hasShadow = true
        }
        let frame = open ? zone : notch
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setFrame(frame, display: true)
            finishClosing()
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = open ? 0.18 : 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(frame, display: true)
            } completionHandler: { [weak self] in
                // Animation completion runs on the main thread.
                MainActor.assumeIsolated { self?.finishClosing() }
            }
        }
    }

    /// Stops drawing the zone once it is back over the notch, unless a drag came back in meanwhile.
    private func finishClosing() {
        guard !isOpen else { return }
        dropView.isOpen = false
        hasShadow = false
    }

    fileprivate func drop(_ content: DroppedContent) {
        onDrop?(content, NotchGeometry.shelfCenter(below: zone, shelfSize: ShelfController.size))
    }

    #if DEBUG
        var debugDropView: NotchDropView { dropView }
    #endif
}

/// Takes drags into the notch. Draws nothing over the notch itself; open, a dark shape continuing the notch down,
/// with what a drop does.
final class NotchDropView: NSView {
    weak var panel: NotchDropPanel?
    private let notchHeight: CGFloat
    var isOpen = false {
        didSet { needsDisplay = true }
    }
    /// A drag is over it: the glow brightens.
    var isTargeted = false {
        didSet { needsDisplay = true }
    }

    init(frame: NSRect, notchHeight: CGFloat) {
        self.notchHeight = notchHeight
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes(DroppedContent.acceptedTypes)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isOpen else {
            // Not quite clear: the window server sends a drag on past pixels with no alpha at all. Behind the notch,
            // nothing shows.
            NSColor.black.withAlphaComponent(0.01).setFill()
            bounds.fill()
            return
        }
        let shape = Self.shape(in: bounds)
        // Black as the notch at the top, a touch lighter below, so it reads as the notch grown down.
        NSGradient(starting: .black, ending: NSColor(white: 0.09, alpha: 1))?.draw(in: shape, angle: -90)

        // A glow along the edge, below the menu bar: faint while waiting, bright with a drag over it.
        let accent = NSColor.controlAccentColor
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height - 1))
            .addClip()
        let glow = NSShadow()
        glow.shadowColor = accent.withAlphaComponent(isTargeted ? 0.9 : 0.4)
        glow.shadowBlurRadius = isTargeted ? 9 : 5
        glow.shadowOffset = .zero
        glow.set()
        accent.withAlphaComponent(isTargeted ? 0.95 : 0.45).setStroke()
        shape.lineWidth = isTargeted ? 2 : 1.25
        shape.stroke()
        NSGraphicsContext.restoreGraphicsState()

        // The app's glyph and what a drop does, in the part below the notch.
        let body = shape.bounds
        let below = NSRect(x: body.minX, y: body.minY, width: body.width, height: body.height - notchHeight)
        let text = "Drop to Open a Shelf" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(isTargeted ? 1 : 0.85),
        ]
        let textSize = text.size(withAttributes: attributes)
        // Still growing (or shrinking): no room below the notch for the label yet.
        guard below.height >= textSize.height + 12 else { return }
        let glyphSize = NSSize(width: 24, height: 24)
        let gap: CGFloat = 9
        let originX = below.midX - (glyphSize.width + gap + textSize.width) / 2
        // Tinted on an image of its own (tinting in place would paint over the background too), in the app icon's amber.
        let template = MenuBarIcon.image(shelvesOpen: true)
        let glyph = NSImage(size: glyphSize, flipped: false) { rect in
            template.draw(in: rect)
            Self.amber.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        glyph.draw(
            in: NSRect(
                x: originX, y: below.midY - glyphSize.height / 2, width: glyphSize.width, height: glyphSize.height))
        text.draw(
            at: NSPoint(x: originX + glyphSize.width + gap, y: below.midY - textSize.height / 2),
            withAttributes: attributes)
    }

    /// The app icon's amber.
    private static let amber = NSColor(srgbRed: 0.96, green: 0.68, blue: 0.27, alpha: 1)

    /// The notch grown down: inward curves where it meets the menu bar, as the notch's own corners are, and rounded
    /// lower corners. A little room is left below for the glow.
    private static func shape(in bounds: NSRect) -> NSBezierPath {
        let shoulder: CGFloat = 10
        let corner: CGFloat = 22
        let left = bounds.minX + shoulder
        let right = bounds.maxX - shoulder
        let bottom = bounds.minY + 8
        let path = NSBezierPath()
        path.move(to: NSPoint(x: bounds.minX, y: bounds.maxY))
        path.curve(
            to: NSPoint(x: left, y: bounds.maxY - shoulder),
            controlPoint1: NSPoint(x: left - shoulder / 2, y: bounds.maxY),
            controlPoint2: NSPoint(x: left, y: bounds.maxY - shoulder / 2))
        path.appendArc(from: NSPoint(x: left, y: bottom), to: NSPoint(x: bounds.midX, y: bottom), radius: corner)
        path.appendArc(from: NSPoint(x: right, y: bottom), to: NSPoint(x: right, y: bounds.maxY), radius: corner)
        path.line(to: NSPoint(x: right, y: bounds.maxY - shoulder))
        path.curve(
            to: NSPoint(x: bounds.maxX, y: bounds.maxY),
            controlPoint1: NSPoint(x: right, y: bounds.maxY - shoulder / 2),
            controlPoint2: NSPoint(x: right + shoulder / 2, y: bounds.maxY))
        path.close()
        return path
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = DroppedContent.dropOperation(allowedBySource: sender.draggingSourceOperationMask)
        Log.shelf.notice("Drag entered the notch; operation \(operation.rawValue, privacy: .public)")
        if operation != [] {
            panel?.setDragInside(true)
        }
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        DroppedContent.dropOperation(allowedBySource: sender.draggingSourceOperationMask)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        Log.shelf.notice("Drag left the notch")
        panel?.setDragInside(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        panel?.setDragInside(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        let offered = (pasteboard.types ?? []).map(\.rawValue).joined(separator: ", ")
        // Read first: a shelf opens only when there is something to put on it.
        guard let content = DroppedContent.read(from: pasteboard) else {
            Log.shelf.error("Notch drop had no usable content. Offered types: \(offered, privacy: .public)")
            return false
        }
        Log.shelf.notice(
            "Notch drop accepted as \(content.kind, privacy: .public). Offered types: \(offered, privacy: .public)")
        panel?.drop(content)
        panel?.setDragInside(false)
        return true
    }
}
