import CoreGraphics

/// Where a display's notch is, and the drop zone that hangs from it (ADR 0015). Rectangles are in AppKit's global
/// screen coordinates (origin at the bottom left of the main display).
public enum NotchGeometry {
    /// The notch: the gap in the menu bar between the area left of it and the area right of it
    /// (`NSScreen.auxiliaryTopLeftArea`, `auxiliaryTopRightArea`), as tall as the inset at the top of the display
    /// (`safeAreaInsets.top`). `nil` for a display without one. Only the areas' widths are used, so it doesn't matter
    /// whether they come in the display's own coordinates or global ones.
    public static func notch(
        screenFrame: CGRect, topInset: CGFloat, leftArea: CGRect?, rightArea: CGRect?
    ) -> CGRect? {
        guard topInset > 0, let leftArea, let rightArea else { return nil }
        let width = screenFrame.width - leftArea.width - rightArea.width
        guard width > 0 else { return nil }
        return CGRect(
            x: screenFrame.minX + leftArea.width, y: screenFrame.maxY - topInset, width: width, height: topInset)
    }

    /// The drop zone's width, and how far it reaches below the notch.
    public static let dropZoneSize = CGSize(width: 300, height: 84)

    /// The zone a drag into the notch opens: centred on the notch, from the top of the display down past the notch,
    /// kept on the display.
    public static func dropZone(below notch: CGRect, on screenFrame: CGRect) -> CGRect {
        let width = max(dropZoneSize.width, notch.width)
        var zone = CGRect(
            x: notch.midX - width / 2, y: screenFrame.maxY - notch.height - dropZoneSize.height, width: width,
            height: notch.height + dropZoneSize.height)
        zone.origin.x = min(max(zone.minX, screenFrame.minX), screenFrame.maxX - zone.width)
        return zone
    }

    /// Between the drop zone and the shelf a drop opens.
    public static let shelfGap: CGFloat = 12

    /// Where the shelf a drop opens is centred: just below the zone, so the user sees where their items went. The
    /// shelf is placed from this point as any other (`NewShelfPlacement.centered`), which keeps it on screen.
    public static func shelfCenter(below zone: CGRect, shelfSize: CGSize) -> CGPoint {
        CGPoint(x: zone.midX, y: zone.minY - shelfGap - shelfSize.height / 2)
    }
}
