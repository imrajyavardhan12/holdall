import Foundation
import Testing

@testable import ShakeDetection

/// Generates pointer samples for a left/right zigzag.
///
/// Each stroke travels `strokeLength` points in `steps` equal increments, one sample every
/// `interval` seconds, alternating direction after every stroke.
private func zigzag(
    strokes: Int,
    strokeLength: Double,
    steps: Int = 5,
    interval: TimeInterval = 0.016,
    startX: Double = 500,
    startTime: TimeInterval = 100
) -> [(x: Double, t: TimeInterval)] {
    var samples: [(x: Double, t: TimeInterval)] = [(startX, startTime)]
    var x = startX
    var t = startTime
    let step = strokeLength / Double(steps)
    for stroke in 0..<strokes {
        let sign: Double = stroke.isMultiple(of: 2) ? 1 : -1
        for _ in 0..<steps {
            x += sign * step
            t += interval
            samples.append((x, t))
        }
    }
    return samples
}

/// Feeds samples and returns the index of the sample that fired, if any.
private func firstFiringIndex(
    _ detector: inout ShakeDetector,
    _ samples: [(x: Double, t: TimeInterval)]
) -> Int? {
    for (index, sample) in samples.enumerated() where detector.addSample(x: sample.x, timestamp: sample.t) {
        return index
    }
    return nil
}

@Suite("ShakeDetector")
struct ShakeDetectorTests {
    @Test func straightDragIsNotAShake() {
        var detector = ShakeDetector(sensitivity: .standard)
        let samples = (0..<200).map { (x: Double($0) * 4, t: 100 + Double($0) * 0.016) }
        #expect(firstFiringIndex(&detector, samples) == nil)
    }

    @Test func fastZigzagWithLongStrokesFires() {
        var detector = ShakeDetector(sensitivity: .standard)
        // 6 strokes produce 5 reversals, each preceded by a 40 pt stroke.
        let samples = zigzag(strokes: 6, strokeLength: 40)
        #expect(firstFiringIndex(&detector, samples) != nil)
        #expect(detector.isRecognized)
    }

    @Test func firesOnTheSampleThatCompletesTheRequiredReversal() throws {
        var detector = ShakeDetector(sensitivity: .standard)
        let samples = zigzag(strokes: 10, strokeLength: 40, steps: 4)
        let index = try #require(firstFiringIndex(&detector, samples))
        // The 5th reversal is the first sample of the 6th stroke: 1 origin sample + 5 strokes × 4 steps.
        #expect(index == 1 + 5 * 4)
    }

    @Test func firesOnlyOncePerGesture() {
        var detector = ShakeDetector(sensitivity: .standard)
        let samples = zigzag(strokes: 20, strokeLength: 40)
        let fired = samples.filter { detector.addSample(x: $0.x, timestamp: $0.t) }
        #expect(fired.count == 1)
    }

    @Test func resetAllowsANewShake() {
        var detector = ShakeDetector(sensitivity: .standard)
        #expect(firstFiringIndex(&detector, zigzag(strokes: 6, strokeLength: 40)) != nil)
        detector.reset()
        #expect(!detector.isRecognized)
        #expect(firstFiringIndex(&detector, zigzag(strokes: 6, strokeLength: 40, startTime: 200)) != nil)
    }

    @Test func strokesShorterThanMinimumDoNotCount() {
        var detector = ShakeDetector(sensitivity: .standard)
        // 15 pt strokes are below the standard 20 pt minimum.
        #expect(firstFiringIndex(&detector, zigzag(strokes: 30, strokeLength: 15)) == nil)
    }

    @Test func tooFewReversalsDoNotFire() {
        var detector = ShakeDetector(sensitivity: .standard)
        // 5 strokes produce only 4 reversals.
        #expect(firstFiringIndex(&detector, zigzag(strokes: 5, strokeLength: 40)) == nil)
    }

    @Test func pauseLongerThanMaximumGapRestartsTheAttempt() {
        var detector = ShakeDetector(sensitivity: .standard)
        let first = zigzag(strokes: 4, strokeLength: 40)  // 3 reversals
        let resumeAt = first.last!.t + 0.5  // longer than the 0.2 s gap
        let second = zigzag(strokes: 4, strokeLength: 40, startX: first.last!.x, startTime: resumeAt)
        #expect(firstFiringIndex(&detector, first + second) == nil)
    }

    @Test func reversalsSpreadBeyondTheWindowDoNotFire() {
        var detector = ShakeDetector(sensitivity: .standard)
        // Each 40 pt stroke takes 0.3 s (10 samples, 30 ms apart): 5 reversals need ~1.5 s,
        // which exceeds the 1 s window even though the pointer never pauses.
        let samples = zigzag(strokes: 12, strokeLength: 40, steps: 10, interval: 0.03)
        #expect(firstFiringIndex(&detector, samples) == nil)
    }

    @Test func verticalMovementIsIgnored() {
        var detector = ShakeDetector(sensitivity: .highest)
        // x never changes; only y would be moving.
        let samples = (0..<100).map { (x: 300.0, t: 100 + Double($0) * 0.016) }
        #expect(firstFiringIndex(&detector, samples) == nil)
    }

    @Test func outOfOrderSamplesAreIgnored() {
        var detector = ShakeDetector(sensitivity: .highest)
        _ = detector.addSample(x: 0, timestamp: 10)
        #expect(detector.addSample(x: 50, timestamp: 9) == false)
        #expect(!detector.isRecognized)
    }

    @Test(arguments: ShakeDetector.Sensitivity.allCases)
    func everySensitivityRecognizesAVigorousShake(_ sensitivity: ShakeDetector.Sensitivity) {
        var detector = ShakeDetector(sensitivity: sensitivity)
        #expect(firstFiringIndex(&detector, zigzag(strokes: 8, strokeLength: 40)) != nil)
    }

    @Test func higherSensitivityAcceptsGentlerShakes() {
        // Three 15 pt strokes: too small for standard and high, enough for highest.
        let gentle = zigzag(strokes: 3, strokeLength: 15)
        var standard = ShakeDetector(sensitivity: .standard)
        var high = ShakeDetector(sensitivity: .high)
        var highest = ShakeDetector(sensitivity: .highest)
        #expect(firstFiringIndex(&standard, gentle) == nil)
        #expect(firstFiringIndex(&high, gentle) == nil)
        #expect(firstFiringIndex(&highest, gentle) != nil)
    }

    @Test func reconfigureAppliesNewThresholdsAndResets() {
        var detector = ShakeDetector(sensitivity: .standard)
        _ = firstFiringIndex(&detector, zigzag(strokes: 6, strokeLength: 40))
        detector.reconfigure(ShakeDetector.Sensitivity.highest.configuration)
        #expect(!detector.isRecognized)
        #expect(detector.configuration == ShakeDetector.Sensitivity.highest.configuration)
    }
}
