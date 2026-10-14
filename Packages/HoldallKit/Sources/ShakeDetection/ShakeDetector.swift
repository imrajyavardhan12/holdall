import Foundation

/// Recognizes a horizontal "shake" of the pointer from a stream of position samples.
///
/// A shake is a run of left/right direction reversals. A reversal counts only when the stroke
/// leading into it covered at least ``Configuration/minimumStrokeLength`` points, so slow drifts
/// and hand tremor are ignored. Counted reversals must all fall inside a rolling
/// ``Configuration/window``, and the pointer must keep moving: a pause longer than
/// ``Configuration/maximumSampleGap`` starts the attempt over.
///
/// The detector is a value type with no clock of its own. Callers pass event timestamps, which
/// keeps it deterministic and trivially testable.
public struct ShakeDetector: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// Number of qualifying direction reversals that completes a shake.
        public var requiredReversals: Int
        /// Minimum horizontal travel, in points, of the stroke before a reversal.
        public var minimumStrokeLength: Double
        /// Longest allowed pause between consecutive samples before the attempt resets.
        public var maximumSampleGap: TimeInterval
        /// All counted reversals must have happened within this trailing interval.
        public var window: TimeInterval

        public init(
            requiredReversals: Int,
            minimumStrokeLength: Double,
            maximumSampleGap: TimeInterval,
            window: TimeInterval
        ) {
            precondition(requiredReversals > 0, "A shake needs at least one reversal")
            precondition(minimumStrokeLength >= 0 && maximumSampleGap > 0 && window > 0)
            self.requiredReversals = requiredReversals
            self.minimumStrokeLength = minimumStrokeLength
            self.maximumSampleGap = maximumSampleGap
            self.window = window
        }
    }

    public enum Sensitivity: String, CaseIterable, Sendable, Codable {
        case standard
        case high
        case highest

        public var configuration: Configuration {
            switch self {
            case .standard:
                Configuration(requiredReversals: 5, minimumStrokeLength: 20, maximumSampleGap: 0.2, window: 1.0)
            case .high:
                Configuration(requiredReversals: 4, minimumStrokeLength: 12, maximumSampleGap: 0.2, window: 1.0)
            case .highest:
                Configuration(requiredReversals: 2, minimumStrokeLength: 5, maximumSampleGap: 0.2, window: 1.0)
            }
        }
    }

    private enum Direction {
        case left
        case right
    }

    public private(set) var configuration: Configuration

    private var lastX: Double?
    private var lastTimestamp: TimeInterval?
    private var direction: Direction?
    private var strokeLength: Double = 0
    private var reversalTimestamps: [TimeInterval] = []
    private var hasFired = false

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    public init(sensitivity: Sensitivity) {
        self.init(configuration: sensitivity.configuration)
    }

    /// Whether the current gesture has already produced a shake.
    public var isRecognized: Bool { hasFired }

    /// Forgets the current gesture. Call when the mouse button is released.
    public mutating func reset() {
        lastX = nil
        lastTimestamp = nil
        direction = nil
        strokeLength = 0
        reversalTimestamps.removeAll(keepingCapacity: true)
        hasFired = false
    }

    public mutating func reconfigure(_ configuration: Configuration) {
        self.configuration = configuration
        reset()
    }

    /// Feeds one pointer sample.
    ///
    /// - Returns: `true` exactly once per gesture, on the sample that completes the shake.
    ///   Later samples return `false` until ``reset()`` is called.
    public mutating func addSample(x: Double, timestamp: TimeInterval) -> Bool {
        guard !hasFired else { return false }

        guard let previousX = lastX, let previousTimestamp = lastTimestamp else {
            beginAttempt(x: x, timestamp: timestamp)
            return false
        }

        // Out-of-order or stale samples carry no useful motion.
        guard timestamp >= previousTimestamp else { return false }

        if timestamp - previousTimestamp > configuration.maximumSampleGap {
            beginAttempt(x: x, timestamp: timestamp)
            return false
        }

        lastTimestamp = timestamp
        let dx = x - previousX
        guard dx != 0 else { return false }
        lastX = x

        let newDirection: Direction = dx < 0 ? .left : .right
        if let direction, direction != newDirection {
            if strokeLength >= configuration.minimumStrokeLength {
                reversalTimestamps.append(timestamp)
            }
            strokeLength = 0
        }
        direction = newDirection
        strokeLength += abs(dx)

        let windowStart = timestamp - configuration.window
        reversalTimestamps.removeAll { $0 < windowStart }

        if reversalTimestamps.count >= configuration.requiredReversals {
            hasFired = true
            return true
        }
        return false
    }

    private mutating func beginAttempt(x: Double, timestamp: TimeInterval) {
        lastX = x
        lastTimestamp = timestamp
        direction = nil
        strokeLength = 0
        reversalTimestamps.removeAll(keepingCapacity: true)
    }
}
