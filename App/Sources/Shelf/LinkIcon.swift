import AppKit
import UniformTypeIdentifiers

/// Draws link file icons: the page's preview image, or the site's icon as a badge on the link icon.
enum LinkIcon {
    private static let side: CGFloat = 512

    /// The preview fitted into a square icon, keeping its shape: icons are square, and setting a portrait
    /// or landscape image as one directly stretches it. The transparent margin is trimmed again where
    /// Holdall shows the preview (`ThumbnailProvider`).
    static func fitted(preview: NSImage) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let size = preview.size
            let scale = min(rect.width / max(size.width, 1), rect.height / max(size.height, 1))
            let fitted = NSSize(width: size.width * scale, height: size.height * scale)
            NSGraphicsContext.current?.imageInterpolation = .high
            preview.draw(
                in: NSRect(
                    x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2, width: fitted.width,
                    height: fitted.height))
            return true
        }
    }

    /// For a link whose page has no usable preview image: the system link icon with the site's icon as a
    /// badge in the corner, so links from different sites can be told apart at a glance.
    static func badged(with siteIcon: NSImage) -> NSImage {
        let base = NSWorkspace.shared.icon(for: UTType(filenameExtension: "webloc") ?? .internetLocation)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            base.draw(in: rect)

            // Bottom right, like the badges Finder puts on documents, clear of the globe.
            let badgeSide = rect.width * 0.46
            let badge = NSRect(
                x: rect.maxX - badgeSide - rect.width * 0.04, y: rect.minY + rect.height * 0.05,
                width: badgeSide, height: badgeSide)
            let radius = badgeSide * 0.225
            let shape = NSBezierPath(roundedRect: badge, xRadius: radius, yRadius: radius)

            // A white backing, so transparent icons read on the light document.
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = badgeSide * 0.06
            shadow.shadowOffset = NSSize(width: 0, height: -badgeSide * 0.02)
            shadow.set()
            NSColor.white.setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()

            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            NSGraphicsContext.current?.imageInterpolation = .high
            siteIcon.draw(in: badge, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()

            NSColor.black.withAlphaComponent(0.12).setStroke()
            shape.lineWidth = badgeSide * 0.012
            shape.stroke()
            return true
        }
    }
}
