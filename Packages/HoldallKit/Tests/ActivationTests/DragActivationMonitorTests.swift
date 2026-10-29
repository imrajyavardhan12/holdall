import AppKit
import Testing

@testable import Activation

@MainActor
@Suite("DragActivationMonitor")
struct DragActivationMonitorTests {
    let pasteboard = NSPasteboard(name: .init("HoldallTests-\(UUID().uuidString)"))

    private func makeMonitor(
        sensitivity: DragActivationMonitor.Sensitivity? = .standard,
        modifiers: NSEvent.ModifierFlags = []
    ) -> (DragActivationMonitor, TriggerLog) {
        let monitor = DragActivationMonitor(shakeSensitivity: sensitivity, dragPasteboard: pasteboard)
        monitor.triggerModifiers = modifiers
        let log = TriggerLog()
        monitor.onTrigger = { log.triggers.append($0) }
        return (monitor, log)
    }

    /// Simulates the drag source writing content to the drag pasteboard.
    private func beginContentDrag() {
        pasteboard.clearContents()
        pasteboard.setString("payload", forType: .string)
    }

    /// Sends a vigorous left/right zigzag: 8 strokes of 40 pt, 16 ms apart.
    private func shake(
        _ monitor: DragActivationMonitor, from start: TimeInterval = 10, modifiers: NSEvent.ModifierFlags = []
    ) {
        var x = 400.0
        var t = start
        for stroke in 0..<8 {
            let sign: Double = stroke.isMultiple(of: 2) ? 1 : -1
            for _ in 0..<4 {
                x += sign * 10
                t += 0.016
                monitor.handle(
                    type: .leftMouseDragged, location: CGPoint(x: x, y: 300), timestamp: t, modifiers: modifiers)
            }
        }
    }

    @Test func shakeDuringContentDragTriggersOnce() {
        let (monitor, log) = makeMonitor()
        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 10, modifiers: [])
        beginContentDrag()
        shake(monitor)
        shake(monitor, from: 20)
        #expect(log.triggers.map(\.reason) == [.shake])
        #expect(log.triggers.first?.location.y == 300)
    }

    @Test func aContentDragReportsWhereItIsAndWhenItEnds() {
        // The notch drop zone opens as a drag nears it (ADR 0015), so it needs each position, after a shelf opened
        // too: a shake may come first.
        let (monitor, log) = makeMonitor()
        var moves: [CGPoint] = []
        var ends = 0
        monitor.onContentDragMove = { moves.append($0) }
        monitor.onContentDragEnd = { ends += 1 }
        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 10, modifiers: [])
        // Before the source writes its content, a drag is no content drag yet.
        monitor.handle(type: .leftMouseDragged, location: CGPoint(x: 1, y: 1), timestamp: 10.1, modifiers: [])
        beginContentDrag()
        shake(monitor)
        monitor.handle(type: .leftMouseDragged, location: CGPoint(x: 700, y: 900), timestamp: 30, modifiers: [])
        #expect(log.triggers.count == 1)
        #expect(moves.count == 33)
        #expect(moves.first != CGPoint(x: 1, y: 1))
        #expect(moves.last == CGPoint(x: 700, y: 900))
        monitor.handle(type: .leftMouseUp, location: .zero, timestamp: 31, modifiers: [])
        #expect(ends == 1)
        // A new press ends nothing more.
        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 32, modifiers: [])
        #expect(ends == 1)
    }

    @Test func aPlainDragReportsNothing() {
        let (monitor, _) = makeMonitor()
        var reported = 0
        monitor.onContentDragMove = { _ in reported += 1 }
        monitor.onContentDragEnd = { reported += 1 }
        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 10, modifiers: [])
        shake(monitor)
        monitor.handle(type: .leftMouseUp, location: .zero, timestamp: 11, modifiers: [])
        #expect(reported == 0)
    }

    @Test func shakeWithoutDragContentIsIgnored() {
        let (monitor, log) = makeMonitor()
        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 10, modifiers: [])
        // No pasteboard write: e.g. the user is selecting text or resizing a window.
        shake(monitor)
        #expect(log.triggers.isEmpty)
    }

    @Test func dragWithoutPrecedingMouseDownIsIgnored() {
        let (monitor, log) = makeMonitor()
        beginContentDrag()
        shake(monitor)
        #expect(log.triggers.isEmpty)
    }

    @Test func mouseUpEndsTheGestureAndAllowsANewOne() {
        let (monitor, log) = makeMonitor()
        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 10, modifiers: [])
        beginContentDrag()
        shake(monitor)
        monitor.handle(type: .leftMouseUp, location: .zero, timestamp: 11, modifiers: [])

        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 20, modifiers: [])
        beginContentDrag()
        shake(monitor, from: 20)
        #expect(log.triggers.count == 2)
    }

    @Test func disabledShakeNeverTriggers() {
        let (monitor, log) = makeMonitor(sensitivity: nil)
        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 10, modifiers: [])
        beginContentDrag()
        shake(monitor)
        #expect(log.triggers.isEmpty)
    }

    @Test func heldModifierTriggersWithoutShaking() {
        let (monitor, log) = makeMonitor(sensitivity: nil, modifiers: [.shift])
        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 10, modifiers: [])
        beginContentDrag()
        monitor.handle(
            type: .leftMouseDragged, location: CGPoint(x: 5, y: 5), timestamp: 10.1, modifiers: [.shift, .capsLock])
        #expect(log.triggers.map(\.reason) == [.modifierKey])
    }

    @Test func partialModifierComboDoesNotTrigger() {
        let (monitor, log) = makeMonitor(sensitivity: nil, modifiers: [.shift, .command])
        monitor.handle(type: .leftMouseDown, location: .zero, timestamp: 10, modifiers: [])
        beginContentDrag()
        monitor.handle(type: .leftMouseDragged, location: CGPoint(x: 5, y: 5), timestamp: 10.1, modifiers: [.shift])
        #expect(log.triggers.isEmpty)
    }
}

/// Reference box so the trigger closure can record into a value the test reads back.
@MainActor
final class TriggerLog {
    var triggers: [DragActivationMonitor.Trigger] = []
}
