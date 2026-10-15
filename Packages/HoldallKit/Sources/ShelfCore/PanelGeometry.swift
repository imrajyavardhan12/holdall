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
}
