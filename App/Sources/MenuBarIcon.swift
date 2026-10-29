import AppKit

/// The menu-bar glyph: the app icon's pile of cards, drawn as a template image so it takes the menu bar's colours
/// (ADR 0014). Outlined while no shelf is open; the front card filled while one is.
enum MenuBarIcon {
    static func image(shelvesOpen: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let back = card(center: NSPoint(x: 11, y: 9.8), degrees: -16)
            let front = card(center: NSPoint(x: 8.2, y: 8), degrees: 0)
            back.lineWidth = 1.3
            back.stroke()
            // The front card hides the back one where they overlap.
            NSGraphicsContext.current?.compositingOperation = .clear
            front.fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            front.lineWidth = 1.3
            if shelvesOpen {
                front.fill()
            }
            front.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = shelvesOpen ? "Holdall, shelves open" : "Holdall"
        return image
    }

    /// A card 9.5 by 12.5 points, rounded, turned clockwise by `degrees` about its centre.
    private static func card(center: NSPoint, degrees: CGFloat) -> NSBezierPath {
        let path = NSBezierPath(
            roundedRect: NSRect(x: -4.75, y: -6.25, width: 9.5, height: 12.5), xRadius: 2, yRadius: 2)
        var transform = AffineTransform(translationByX: center.x, byY: center.y)
        transform.rotate(byDegrees: -degrees)
        path.transform(using: transform)
        return path
    }
}
