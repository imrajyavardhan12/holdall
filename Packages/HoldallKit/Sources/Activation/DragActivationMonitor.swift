import AppKit
import ShakeDetection

/// Watches drags in other apps and decides when to open a shelf.
///
/// Works without Accessibility permission: global monitors for *mouse* events are allowed for
/// any app, sandboxed or not. Two signals combine:
///
/// 1. The drag pasteboard's `changeCount`, snapshotted at mouse-down. A drag that carries content
///    (files, text, images) writes to that pasteboard; a plain mouse drag (selecting text,
///    resizing a window) does not. Only content drags can trigger a shelf.
/// 2. Pointer motion during the content drag, fed to a ``ShakeDetector``, or a held modifier key.
///
/// Global monitors never see events delivered to this app, so drags that start on a shelf are
/// ignored automatically.
@MainActor
public final class DragActivationMonitor {
    public typealias Sensitivity = ShakeDetector.Sensitivity

    public enum Reason: Sendable, Equatable {
        case shake
        case modifierKey
    }

    public struct Trigger: Sendable, Equatable {
        public let reason: Reason
        /// Pointer location in global screen coordinates (origin at the bottom-left of the main screen).
        public let location: CGPoint
    }

    /// Called at most once per drag, on the main thread.
    public var onTrigger: ((Trigger) -> Void)?
    /// Called with each pointer position (global screen coordinates) of a drag that carries content, after a trigger
    /// too, on the main thread. The notch drop zone opens as a drag nears it (ADR 0015).
    public var onContentDragMove: ((CGPoint) -> Void)?
    /// Called once when a drag that carried content ends.
    public var onContentDragEnd: (() -> Void)?

    /// `nil` disables the shake gesture.
    public var shakeSensitivity: Sensitivity? {
        didSet {
            if let shakeSensitivity {
                detector.reconfigure(shakeSensitivity.configuration)
            } else {
                detector.reset()
            }
        }
    }

    /// Holding all of these during a content drag opens a shelf immediately. Empty disables it.
    public var triggerModifiers: NSEvent.ModifierFlags = []

    public private(set) var isRunning = false

    private let dragPasteboard: NSPasteboard
    private var monitors: [Any] = []
    private var detector: ShakeDetector
    private var gesture: Gesture?

    private struct Gesture {
        let baselineChangeCount: Int
        /// Once the drag pasteboard has changed, the drag carries content for the rest of the gesture.
        /// Caching it avoids a pasteboard-server round trip on every subsequent mouse-dragged event.
        var carriesContent = false
        var hasTriggered = false
    }

    public init(
        shakeSensitivity: Sensitivity? = .standard,
        dragPasteboard: NSPasteboard = NSPasteboard(name: .drag)
    ) {
        self.shakeSensitivity = shakeSensitivity
        self.dragPasteboard = dragPasteboard
        self.detector = ShakeDetector(sensitivity: shakeSensitivity ?? .standard)
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        let masks: [NSEvent.EventTypeMask] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        monitors = masks.compactMap { mask in
            NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                // Global monitor handlers run on the main thread.
                MainActor.assumeIsolated {
                    self?.handle(
                        type: event.type, location: event.locationInWindow,
                        timestamp: event.timestamp, modifiers: event.modifierFlags)
                }
            }
        }
    }

    public func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        endGesture()
        isRunning = false
    }

    /// Processes one mouse event. Internal so tests can drive the state machine without real events.
    func handle(type: NSEvent.EventType, location: CGPoint, timestamp: TimeInterval, modifiers: NSEvent.ModifierFlags) {
        switch type {
        case .leftMouseDown:
            endGesture()
            gesture = Gesture(baselineChangeCount: dragPasteboard.changeCount)

        case .leftMouseDragged:
            guard var current = gesture else { return }
            if !current.carriesContent {
                guard dragPasteboard.changeCount != current.baselineChangeCount else { return }
                current.carriesContent = true
                gesture = current
            }
            onContentDragMove?(location)
            guard !current.hasTriggered else { return }

            if let reason = triggerReason(location: location, timestamp: timestamp, modifiers: modifiers) {
                current.hasTriggered = true
                gesture = current
                onTrigger?(Trigger(reason: reason, location: location))
            }

        case .leftMouseUp:
            endGesture()

        default:
            break
        }
    }

    private func triggerReason(location: CGPoint, timestamp: TimeInterval, modifiers: NSEvent.ModifierFlags) -> Reason?
    {
        let held = modifiers.intersection(.deviceIndependentFlagsMask)
        if !triggerModifiers.isEmpty, held.isSuperset(of: triggerModifiers) {
            return .modifierKey
        }
        if shakeSensitivity != nil, detector.addSample(x: location.x, timestamp: timestamp) {
            return .shake
        }
        return nil
    }

    private func endGesture() {
        if gesture?.carriesContent == true {
            onContentDragEnd?()
        }
        gesture = nil
        detector.reset()
    }
}
