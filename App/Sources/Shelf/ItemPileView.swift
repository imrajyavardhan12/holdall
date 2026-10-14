import AppKit
import ShelfCore

/// Shows a shelf's items as a loose pile: the newest in front, older ones fanned behind it.
///
/// Each visible item is its own layer, so items can be tilted individually and animate into
/// place when added. Content previews are drawn as small photo cards with a white border;
/// plain file icons are drawn as-is.
final class ItemPileView: NSView {
    struct Entry: Equatable {
        let id: UUID
        let image: NSImage
        /// A content preview (photo, PDF page) rather than a generic file icon.
        let isPreview: Bool
    }

    /// Fades the pile while its items are being dragged out.
    var isDimmed = false {
        didSet { animate { self.pileLayer.opacity = self.isDimmed ? 0.3 : 1 } }
    }

    /// Lifts the pile slightly while a drag hovers over the shelf.
    var isLifted = false {
        didSet {
            guard isLifted != oldValue else { return }
            animate(duration: 0.25) {
                self.pileLayer.transform = self.isLifted ? CATransform3DMakeScale(1.07, 1.07, 1) : CATransform3DIdentity
            }
        }
    }

    /// The front item's frame in this view's coordinates, used as the drag image origin.
    var frontItemFrame: NSRect {
        guard let front = entries.first, let layer = itemLayers[front.id] else { return bounds }
        return layer.frame
    }

    #if DEBUG
        var debugLayerSummary: String {
            "pile opacity=\(pileLayer.opacity) transform.m11=\(pileLayer.transform.m11) | "
                + entries.compactMap { entry in
                    itemLayers[entry.id].map { "op=\($0.opacity) anims=\($0.animationKeys() ?? [])" }
                }.joined(separator: "; ")
        }
    #endif

    private(set) var entries: [Entry] = []
    private let pileLayer = CALayer()
    private var itemLayers: [UUID: ItemLayer] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        pileLayer.masksToBounds = false
        layer?.addSublayer(pileLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { false }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Center-anchored so lifting scales around the middle of the pile.
        pileLayer.bounds = bounds
        pileLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        pileLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        arrange(animated: false)
    }

    /// Shows `entries`, front first. New entries drop in; removed ones fade out.
    func setEntries(_ newEntries: [Entry], animated: Bool) {
        let visible = Array(newEntries.prefix(PileLayout.maximumVisibleLayers))
        let visibleIDs = Set(visible.map(\.id))
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        for (id, layer) in itemLayers where !visibleIDs.contains(id) {
            itemLayers[id] = nil
            if shouldAnimate {
                animate(duration: 0.2, { layer.opacity = 0 }, completion: { layer.removeFromSuperlayer() })
            } else {
                layer.removeFromSuperlayer()
            }
        }

        var arriving: [ItemLayer] = []
        for entry in visible {
            if let existing = itemLayers[entry.id] {
                existing.setContent(entry)
            } else {
                let layer = ItemLayer(entry: entry, contentsScale: window?.backingScaleFactor ?? 2)
                itemLayers[entry.id] = layer
                pileLayer.addSublayer(layer)
                arriving.append(layer)
            }
        }

        entries = visible
        arrange(animated: shouldAnimate, arriving: arriving)
    }

    /// Positions every visible layer according to its depth in the pile.
    private func arrange(animated: Bool, arriving: [ItemLayer] = []) {
        let geometry = PileLayout.layers(forItemCount: entries.count)
        let side = min(bounds.width, bounds.height)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        // Sublayer order is the drawing order: back to front, so the newest item is drawn last.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in entries.reversed() {
            if let layer = itemLayers[entry.id] {
                pileLayer.addSublayer(layer)
            }
        }
        CATransaction.commit()

        func apply() {
            for (depth, entry) in entries.enumerated() {
                guard let layer = itemLayers[entry.id], depth < geometry.count else { continue }
                let placement = geometry[depth]
                layer.bounds = CGRect(origin: .zero, size: layer.fittedSize(in: side))
                layer.position = CGPoint(x: center.x, y: center.y + placement.yOffset)
                layer.transform = CATransform3DMakeRotation(placement.angle * .pi / 180, 0, 0, 1)
                layer.opacity = Float(placement.opacity)
            }
        }

        guard animated else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            apply()
            CATransaction.commit()
            return
        }

        // Arriving layers start large and transparent at their final spot, then settle with a spring.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        apply()
        for layer in arriving {
            layer.opacity = 0
        }
        CATransaction.commit()

        animate(duration: 0.35) { apply() }
        for layer in arriving {
            let drop = CASpringAnimation(keyPath: "transform.scale")
            drop.fromValue = 1.35
            drop.toValue = 1
            drop.damping = 14
            drop.stiffness = 220
            drop.mass = 1
            drop.duration = drop.settlingDuration
            layer.add(drop, forKey: "drop-in")
        }
    }

    private func animate(duration: CFTimeInterval = 0.2, _ changes: () -> Void, completion: (() -> Void)? = nil) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        CATransaction.setCompletionBlock(completion)
        changes()
        CATransaction.commit()
    }
}

/// One item in the pile: a shadowed container with the image inside.
private final class ItemLayer: CALayer {
    private let imageLayer = CALayer()
    private var imageSize = CGSize(width: 1, height: 1)
    private var isPreview = false

    init(entry: ItemPileView.Entry, contentsScale: CGFloat) {
        super.init()
        self.contentsScale = contentsScale
        imageLayer.contentsScale = contentsScale
        imageLayer.contentsGravity = .resizeAspect
        addSublayer(imageLayer)
        setContent(entry)
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setContent(_ entry: ItemPileView.Entry) {
        // Swapping an icon for its thumbnail should be instant, not a cross-fade of every property.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        isPreview = entry.isPreview
        imageSize = entry.image.size
        imageLayer.contents = entry.image.layerContents(forContentsScale: contentsScale)

        shadowColor = NSColor.black.cgColor
        shadowOffset = CGSize(width: 0, height: -2)
        if isPreview {
            // A printed-photo look: white mat, rounded corners, soft shadow.
            backgroundColor = NSColor.white.cgColor
            cornerRadius = 5
            imageLayer.cornerRadius = 3
            imageLayer.masksToBounds = true
            shadowOpacity = 0.35
            shadowRadius = 4
        } else {
            backgroundColor = nil
            cornerRadius = 0
            imageLayer.cornerRadius = 0
            imageLayer.masksToBounds = false
            shadowOpacity = 0.25
            shadowRadius = 3
        }
        setNeedsLayout()
    }

    /// Size of the layer inside a square of side `side`.
    func fittedSize(in side: CGFloat) -> CGSize {
        guard isPreview else { return CGSize(width: side, height: side) }
        let box = side * 0.86
        let scale = min(box / max(imageSize.width, 1), box / max(imageSize.height, 1))
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    override func layoutSublayers() {
        super.layoutSublayers()
        let mat: CGFloat = isPreview ? 3 : 0
        imageLayer.frame = bounds.insetBy(dx: mat, dy: mat)
        shadowPath =
            isPreview
            ? CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil) : nil
    }
}
