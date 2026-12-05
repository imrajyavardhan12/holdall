import AppKit

/// Subtle Force Touch trackpad feedback at tactile moments: opening a shelf, crossing the docking edge, or landing a
/// drop. Requires no permissions and silently does nothing on Macs without a haptic trackpad.
@MainActor
enum Haptics {
    /// A light snap: a gesture triggered, the notch zone opened, or a dragged shelf crossed the docking threshold.
    static func align() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// A crisp confirmation: dropped content landed on a shelf.
    static func confirm() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
}
