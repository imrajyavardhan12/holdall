import AppKit

/// The translucent surface behind a shelf's content.
///
/// macOS 26 and later get Liquid Glass (`NSGlassEffectView`), which draws its own rim and depth.
/// Earlier systems fall back to a blurred `NSVisualEffectView`. The surface is a function of three
/// inputs (style, light/dark appearance, drop highlight) and re-renders whenever one changes.
@MainActor
final class ShelfBackdrop {
    let view: NSView
    /// Liquid Glass renders its own edge and shadow, so the window must not add a second shadow.
    let drawsOwnShadow: Bool

    var style: ShelfAppearance = .glass {
        didSet { if style != oldValue { render() } }
    }
    var isDark = false {
        didSet { if isDark != oldValue { render() } }
    }
    var isHighlighted = false {
        didSet { if isHighlighted != oldValue { render() } }
    }
    /// The shelf's color, if it has one (`ShelfLabel`).
    var tint: NSColor? {
        didSet { if tint != oldValue { render() } }
    }

    private let renderer: (ShelfBackdrop) -> Void
    private let installContent: (NSView) -> Void

    private init(
        view: NSView,
        drawsOwnShadow: Bool,
        renderer: @escaping (ShelfBackdrop) -> Void,
        installContent: @escaping (NSView) -> Void
    ) {
        self.view = view
        self.drawsOwnShadow = drawsOwnShadow
        self.renderer = renderer
        self.installContent = installContent
    }

    /// Places `content` inside the surface, filling it, so it gets the surface's vibrancy.
    func setContent(_ content: NSView) { installContent(content) }

    func render() { renderer(self) }

    static func make(cornerRadius: CGFloat) -> ShelfBackdrop {
        let backdrop: ShelfBackdrop
        if #available(macOS 26.0, *) {
            backdrop = makeGlass(cornerRadius: cornerRadius)
        } else {
            backdrop = makeVisualEffect(cornerRadius: cornerRadius)
        }
        backdrop.render()
        return backdrop
    }

    /// Highlight tint while a drag hovers over the shelf.
    private static var highlightTint: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.35) }

    @available(macOS 26.0, *)
    private static func makeGlass(cornerRadius: CGFloat) -> ShelfBackdrop {
        let glass = NSGlassEffectView()
        glass.cornerRadius = cornerRadius
        return ShelfBackdrop(
            view: glass,
            drawsOwnShadow: true,
            renderer: { backdrop in
                glass.style = backdrop.style == .clear ? .clear : .regular
                if backdrop.isHighlighted {
                    glass.tintColor = highlightTint
                } else if let tint = backdrop.tint {
                    glass.tintColor = tint
                } else if backdrop.style == .glass, backdrop.isDark {
                    // A light dim keeps content legible over bright windows in Dark Mode
                    // without losing the see-through look.
                    glass.tintColor = NSColor.black.withAlphaComponent(0.3)
                } else {
                    glass.tintColor = nil
                }
            },
            installContent: { content in
                glass.contentView = content
                fill(glass, with: content)
            }
        )
    }

    private static func makeVisualEffect(cornerRadius: CGFloat) -> ShelfBackdrop {
        let effect = NSVisualEffectView()
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 2
        // The blur has no tint of its own: a colored layer over it, under the content.
        let tintLayer = CALayer()
        tintLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        effect.layer?.addSublayer(tintLayer)
        return ShelfBackdrop(
            view: effect,
            drawsOwnShadow: false,
            renderer: { backdrop in
                effect.material = backdrop.style == .clear ? .fullScreenUI : .popover
                tintLayer.frame = effect.bounds
                tintLayer.backgroundColor = backdrop.tint?.cgColor
                effect.layer?.borderColor =
                    backdrop.isHighlighted ? highlightTint.withAlphaComponent(0.8).cgColor : NSColor.clear.cgColor
            },
            installContent: { content in
                effect.addSubview(content)
                fill(effect, with: content)
            }
        )
    }

    private static func fill(_ container: NSView, with content: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = [.width, .height]
        content.frame = container.bounds
    }
}
