import CoreGraphics

/// Frame arithmetic for resizing a shelf, such as opening and closing its item list.
public enum PanelGeometry {
    /// `frame` resized to `size`, keeping the top edge and the horizontal center where they were, then
    /// moved as little as needed to stay inside `visible` (screen coordinates, origin bottom-left).
    ///
    /// Anchoring at the top center means the shelf grows downward under the pointer and shrinks back to
    /// where it was. If the panel is larger than `visible`, its top-left corner stays on screen.
    public static func resized(_ frame: CGRect, to size: CGSize, within visible: CGRect) -> CGRect {
        let x = frame.midX - size.width / 2
        let y = frame.maxY - size.height
        return CGRect(
            x: max(min(x, visible.maxX - size.width), visible.minX),
            y: min(max(y, visible.minY), visible.maxY - size.height),
            width: size.width,
            height: size.height
        )
    }

    /// The frame to collapse an open list back to. If the panel hasn't moved since it opened, the shelf
    /// returns to exactly where it was, even when opening had to push the list to stay on screen; otherwise
    /// it shrinks around where the list is now (`resized`). Either way it stays inside `visible`.
    ///
    /// - Parameter opened: The frame before opening and the frame opening produced.
    public static func collapsed(
        _ frame: CGRect, to size: CGSize, opened: (from: CGRect, to: CGRect), within visible: CGRect
    ) -> CGRect {
        let unmoved = abs(frame.minX - opened.to.minX) < 1 && abs(frame.minY - opened.to.minY) < 1
        guard unmoved, opened.from.size == size else { return resized(frame, to: size, within: visible) }
        // Resizing to its own size leaves a frame in place, only pulling it back on screen.
        return resized(opened.from, to: size, within: visible)
    }
}
