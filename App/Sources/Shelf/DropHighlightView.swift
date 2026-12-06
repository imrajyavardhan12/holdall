import AppKit

/// Glowing ring around the shelf edge while a drag hovers over it.
///
/// A conic gradient in the accent color sweeps around the rounded border, with a soft outer glow.
/// On drop the ring flashes once and fades. With Reduce Motion the ring stays still.
final class DropHighlightView: NSView {
    private let cornerRadius: CGFloat
    private let lineWidth: CGFloat = 3

    private let glowLayer = CAShapeLayer()
    private let ringContainer = CALayer()
    private let ringMask = CAShapeLayer()
    private let gradientLayer = CAGradientLayer()

    private(set) var isActive = false
    /// Optional shelf label color to tint the drop ring instead of the default system accent.
    var tintColor: NSColor? {
        didSet { if tintColor != oldValue { updateColors() } }
    }

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.opacity = 0

        glowLayer.fillColor = nil
        glowLayer.lineWidth = 1.5
        glowLayer.shadowOffset = .zero
        glowLayer.shadowRadius = 9
        glowLayer.shadowOpacity = 0.9

        ringMask.fillColor = nil
        ringMask.strokeColor = NSColor.black.cgColor
        ringMask.lineWidth = lineWidth
        ringContainer.mask = ringMask

        gradientLayer.type = .conic
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 0)
        ringContainer.addSublayer(gradientLayer)

        layer?.addSublayer(glowLayer)
        layer?.addSublayer(ringContainer)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Never intercepts clicks or drags; it is purely decorative.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inset = lineWidth / 2
        let path = CGPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            cornerWidth: cornerRadius - inset, cornerHeight: cornerRadius - inset, transform: nil)
        ringContainer.frame = bounds
        ringMask.frame = bounds
        ringMask.path = path
        glowLayer.frame = bounds
        glowLayer.path = path
        // The gradient must cover the ring at any rotation, so it spans the diagonal.
        let diagonal = hypot(bounds.width, bounds.height)
        gradientLayer.bounds = CGRect(x: 0, y: 0, width: diagonal, height: diagonal)
        gradientLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if active, !reduceMotion {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 2.4
            spin.repeatCount = .infinity
            gradientLayer.add(spin, forKey: "spin")
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(active ? 0.15 : 0.3)
        CATransaction.setCompletionBlock { [weak self] in
            if self?.isActive == false {
                self?.gradientLayer.removeAnimation(forKey: "spin")
            }
        }
        layer?.opacity = active ? 1 : 0
        CATransaction.commit()
    }

    /// A brief, brighter pulse that confirms a drop, then fades the ring out.
    func flashAndHide() {
        isActive = false
        guard let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            layer?.opacity = 0
            return
        }
        let pulse = CABasicAnimation(keyPath: "lineWidth")
        pulse.fromValue = lineWidth
        pulse.toValue = lineWidth * 2.5
        pulse.duration = 0.16
        pulse.autoreverses = true
        ringMask.add(pulse, forKey: "pulse")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = CACurrentMediaTime() + 0.25
        fade.duration = 0.3
        fade.fillMode = .backwards
        layer.add(fade, forKey: "fade")
        layer.opacity = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            if self?.isActive == false {
                self?.gradientLayer.removeAnimation(forKey: "spin")
            }
        }
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = tintColor ?? NSColor.controlAccentColor
            let light = accent.blended(withFraction: 0.55, of: .white) ?? accent
            gradientLayer.colors = [accent, light, NSColor.white, light, accent, accent].map(\.cgColor)
            gradientLayer.locations = [0, 0.18, 0.25, 0.32, 0.5, 1]
            glowLayer.strokeColor = accent.withAlphaComponent(0.9).cgColor
            glowLayer.shadowColor = accent.cgColor
        }
    }
}
