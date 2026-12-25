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

    /// Highlight tint while a drag hovers over the shelf; matches the shelf's label color when set.
    private var highlightTint: NSColor {
        (tint?.withAlphaComponent(1) ?? NSColor.controlAccentColor).withAlphaComponent(0.35)
    }

    @available(macOS 26.0, *)
    private static func makeGlass(cornerRadius: CGFloat) -> ShelfBackdrop {
        let glass = NSGlassEffectView()
        glass.cornerRadius = cornerRadius
        glass.wantsLayer = true
        // For the Increase Contrast outline, which the layer draws: the glass's own radius doesn't round it.
        glass.layer?.cornerRadius = cornerRadius
        glass.layer?.cornerCurve = .circular
        return ShelfBackdrop(
            view: glass,
            drawsOwnShadow: true,
            renderer: { backdrop in
                let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                glass.style = (backdrop.style == .clear && !reduceTransparency) ? .clear : .regular
                if backdrop.isHighlighted {
                    glass.tintColor = backdrop.highlightTint
                } else if reduceTransparency {
                    let base = NSColor.windowBackgroundColor
                    glass.tintColor =
                        backdrop.tint.flatMap { base.blended(withFraction: 0.2, of: $0) }
                        ?? base.withAlphaComponent(0.96)
                } else if let tint = backdrop.tint {
                    glass.tintColor = tint
                } else if backdrop.style == .glass, backdrop.isDark {
                    // A light dim keeps content legible over bright windows in Dark Mode
                    // without losing the see-through look.
                    glass.tintColor = NSColor.black.withAlphaComponent(0.3)
                } else {
                    glass.tintColor = nil
                }
                glass.effectiveAppearance.performAsCurrentDrawingAppearance {
                    glass.layer?.borderWidth = increaseContrast ? 1.5 : 0
                    glass.layer?.borderColor =
                        increaseContrast ? NSColor.labelColor.withAlphaComponent(0.35).cgColor : nil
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
                let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                effect.material =
                    reduceTransparency ? .windowBackground : (backdrop.style == .clear ? .fullScreenUI : .popover)
                tintLayer.frame = effect.bounds
                effect.effectiveAppearance.performAsCurrentDrawingAppearance {
                    if reduceTransparency {
                        let solid = NSColor.windowBackgroundColor
                        tintLayer.backgroundColor =
                            (backdrop.tint.flatMap { solid.blended(withFraction: 0.18, of: $0) } ?? solid).cgColor
                    } else {
                        tintLayer.backgroundColor = backdrop.tint?.cgColor
                    }
                    if backdrop.isHighlighted {
                        effect.layer?.borderWidth = 2
                        effect.layer?.borderColor = backdrop.highlightTint.withAlphaComponent(0.8).cgColor
                    } else if increaseContrast {
                        effect.layer?.borderWidth = 1.5
                        effect.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.35).cgColor
                    } else {
                        effect.layer?.borderWidth = 0
                        effect.layer?.borderColor = NSColor.clear.cgColor
                    }
                }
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
