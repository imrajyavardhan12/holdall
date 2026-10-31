// Sends real mouse and keyboard input, for driving manual QA steps from a script (`make qa-tools` builds it
// as `holdall-qa-input`).
// Needs the terminal to be allowed to control the computer (System Settings > Privacy & Security >
// Accessibility). Points are AppKit screen coordinates: origin at the bottom left of the main display,
// as the app's debug logs print them.
//
//   holdall-qa-input drag X1 Y1 X2 Y2 [cmd|opt]
//       Press, drag, release. The modifier is held once the drag has started (holding it at the press
//       would change a list's selection).
//   holdall-qa-input fling X1 Y1 X2 Y2
//       Press, throw quickly (0.1 s) and let go while still moving.
//   holdall-qa-input move X Y
//       Moves the pointer without pressing, as hovering does.
//   holdall-qa-input click X Y [cmd]
//   holdall-qa-input doubleclick X Y
//   holdall-qa-input rightclick X Y
//   holdall-qa-input dragvia X1 Y1 XV YV X2 Y2 [SECONDS]
//       Press, drag to XV YV, hover there SECONDS (default 1; 0 passes straight on), drag on to X2 Y2, release. Ending where the drag began drops nothing,
//       so a destination can be checked by hovering alone.
//   holdall-qa-input shake X1 Y1 X2 Y2
//       Press, drag to X2 Y2, shake from side to side there (as a hand opening a shelf would), hover, release.
//   holdall-qa-input key CODE [ctrl|opt|shift|cmd...]
//       A virtual key code (49 Space, 53 Escape, 125 Down, 126 Up), pressed with the modifiers held.
//   holdall-qa-input windows [OWNER...]
//       On-screen windows of the given apps (default the Debug build, "Holdall Debug", and Finder), front to back,
//       in window-server coordinates (origin top left).
//   holdall-qa-input service NAME ITEM...
//       Sends a Services menu item, as another app would (`NSPerformService`): ITEMs that are paths as files, else
//       the words as text. Needs no Accessibility. NAME: "Add to Holdall Debug Shelf".
import AppKit
import CoreGraphics
import Foundation

let mainHeight = Double(CGDisplayBounds(CGMainDisplayID()).height)
let source = CGEventSource(stateID: .hidSystemState)

func screenPoint(_ x: String, _ y: String) -> CGPoint {
    guard let x = Double(x), let y = Double(y) else { fail("coordinates must be numbers") }
    return CGPoint(x: x, y: mainHeight - y)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("holdall-qa-input: \(message)\n".utf8))
    exit(1)
}

func pause(_ seconds: Double) { usleep(useconds_t(seconds * 1_000_000)) }

func mouse(_ type: CGEventType, _ point: CGPoint, button: CGMouseButton = .left, flags: CGEventFlags = []) {
    guard
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
    else { fail("could not create a mouse event") }
    event.flags = flags
    event.post(tap: .cghidEventTap)
}

func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = []) {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else {
        fail("could not create a key event")
    }
    event.flags = flags
    event.post(tap: .cghidEventTap)
}

/// Key code and flag of a modifier name.
func modifier(_ name: String) -> (code: CGKeyCode, flag: CGEventFlags) {
    switch name {
    case "cmd": (55, .maskCommand)
    case "opt": (58, .maskAlternate)
    case "ctrl": (59, .maskControl)
    case "shift": (56, .maskShift)
    default: fail("unknown modifier \(name); use cmd, opt, ctrl or shift")
    }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "drag" where args.count >= 5:
    let from = screenPoint(args[1], args[2])
    let to = screenPoint(args[3], args[4])
    let held = args.count > 5 ? modifier(args[5]) : nil
    mouse(.mouseMoved, from)
    pause(0.3)
    mouse(.leftMouseDown, from)
    pause(0.25)
    // A few small steps first, so the source recognizes a drag before the pointer travels.
    for step in 1...6 {
        mouse(.leftMouseDragged, CGPoint(x: from.x + Double(step) * 2, y: from.y + Double(step) * 2))
        pause(0.03)
    }
    var flags: CGEventFlags = []
    let steps = 40
    for step in 1...steps {
        if let held, step == steps / 2 {
            key(held.code, down: true, flags: held.flag)
            flags = held.flag
            pause(0.05)
        }
        let t = Double(step) / Double(steps)
        mouse(
            .leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), flags: flags)
        pause(0.02)
    }
    // Hover so the destination can accept, as a hand would.
    for wiggle in 0..<10 {
        mouse(.leftMouseDragged, CGPoint(x: to.x + Double(wiggle % 2), y: to.y), flags: flags)
        pause(0.05)
    }
    mouse(.leftMouseUp, to, flags: flags)
    pause(0.1)
    if let held { key(held.code, down: false) }
case "fling" where args.count >= 5:
    let from = screenPoint(args[1], args[2])
    let to = screenPoint(args[3], args[4])
    mouse(.mouseMoved, from)
    pause(0.3)
    mouse(.leftMouseDown, from)
    pause(0.25)
    let steps = 10
    for step in 1...steps {
        let t = Double(step) / Double(steps)
        mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
        pause(0.01)
    }
    mouse(.leftMouseUp, to)
    pause(0.1)
case "move" where args.count >= 3:
    mouse(.mouseMoved, screenPoint(args[1], args[2]))
case "click" where args.count >= 3:
    let point = screenPoint(args[1], args[2])
    let held = args.count > 3 ? modifier(args[3]) : nil
    if let held {
        key(held.code, down: true, flags: held.flag)
        pause(0.05)
    }
    mouse(.mouseMoved, point)
    pause(0.15)
    mouse(.leftMouseDown, point, flags: held?.flag ?? [])
    pause(0.08)
    mouse(.leftMouseUp, point, flags: held?.flag ?? [])
    pause(0.1)
    if let held { key(held.code, down: false) }
case "doubleclick" where args.count >= 3:
    let point = screenPoint(args[1], args[2])
    mouse(.mouseMoved, point)
    pause(0.15)
    for click in 1...2 {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard
                let event = CGEvent(
                    mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            else { fail("could not create a mouse event") }
            event.setIntegerValueField(.mouseEventClickState, value: Int64(click))
            event.post(tap: .cghidEventTap)
            pause(0.04)
        }
    }
case "rightclick" where args.count >= 3:
    let point = screenPoint(args[1], args[2])
    mouse(.mouseMoved, point)
    pause(0.15)
    mouse(.rightMouseDown, point, button: .right)
    pause(0.08)
    mouse(.rightMouseUp, point, button: .right)
case "dragvia" where args.count >= 7:
    let from = screenPoint(args[1], args[2])
    let via = screenPoint(args[3], args[4])
    let to = screenPoint(args[5], args[6])
    let hover = args.count > 7 ? Double(args[7]) ?? 1 : 1
    mouse(.mouseMoved, from)
    pause(0.3)
    mouse(.leftMouseDown, from)
    pause(0.25)
    for step in 1...6 {
        mouse(.leftMouseDragged, CGPoint(x: from.x + Double(step) * 2, y: from.y + Double(step) * 2))
        pause(0.03)
    }
    for (start, end) in [(from, via), (via, to)] {
        let steps = 30
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            mouse(
                .leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
            pause(0.02)
        }
        if end == via {
            for wiggle in 0..<Int(hover / 0.05) {
                mouse(.leftMouseDragged, CGPoint(x: via.x + Double(wiggle % 2), y: via.y))
                pause(0.05)
            }
        }
    }
    mouse(.leftMouseUp, to)
    pause(0.1)
case "shake" where args.count >= 5:
    let from = screenPoint(args[1], args[2])
    let to = screenPoint(args[3], args[4])
    mouse(.mouseMoved, from)
    pause(0.3)
    mouse(.leftMouseDown, from)
    pause(0.25)
    for step in 1...6 {
        mouse(.leftMouseDragged, CGPoint(x: from.x + Double(step) * 2, y: from.y + Double(step) * 2))
        pause(0.03)
    }
    let steps = 30
    for step in 1...steps {
        let t = Double(step) / Double(steps)
        mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
        pause(0.02)
    }
    // Eight swings of 60 points, 0.08 s each: well past the least sensitive setting.
    for swing in 0..<8 {
        let side = swing.isMultiple(of: 2) ? 30.0 : -30.0
        for step in 1...4 {
            mouse(.leftMouseDragged, CGPoint(x: to.x + side * Double(step) / 4, y: to.y))
            pause(0.02)
        }
    }
    for wiggle in 0..<25 {
        mouse(.leftMouseDragged, CGPoint(x: to.x + Double(wiggle % 2), y: to.y))
        pause(0.05)
    }
    mouse(.leftMouseUp, to)
    pause(0.1)
case "key" where args.count >= 2:
    guard let code = CGKeyCode(args[1]) else { fail("key code must be a number") }
    let held = args.dropFirst(2).map(modifier)
    let flags = held.reduce(CGEventFlags()) { $0.union($1.flag) }
    var down: CGEventFlags = []
    for modifier in held {
        down.formUnion(modifier.flag)
        key(modifier.code, down: true, flags: down)
        pause(0.03)
    }
    key(code, down: true, flags: flags)
    pause(0.05)
    key(code, down: false, flags: flags)
    for modifier in held.reversed() {
        down.subtract(modifier.flag)
        key(modifier.code, down: false, flags: down)
        pause(0.03)
    }
case "windows":
    let owners = args.count > 1 ? Array(args.dropFirst()) : ["Holdall Debug", "Finder"]
    let windows =
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    for window in windows {
        guard let owner = window[kCGWindowOwnerName as String] as? String, owners.contains(owner),
            let bounds = window[kCGWindowBounds as String] as? [String: Double],
            let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"]
        else { continue }
        let layer = window[kCGWindowLayer as String] as? Int ?? 0
        print("\(owner) layer \(layer) bounds \(Int(x)) \(Int(y)) \(Int(width)) \(Int(height))")
    }
case "service" where args.count >= 3:
    let items = Array(args.dropFirst(2))
    let pasteboard = NSPasteboard(name: .init("HoldallQAService-\(UUID().uuidString)"))
    pasteboard.clearContents()
    if items.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) {
        pasteboard.writeObjects(items.map { URL(fileURLWithPath: $0).standardizedFileURL as NSURL })
    } else {
        pasteboard.setString(items.joined(separator: " "), forType: .string)
    }
    let sent = NSPerformService(args[1], pasteboard)
    // It returns once the request is on its way (about 40 ms), before the service has read the pasteboard.
    pause(3)
    pasteboard.releaseGlobally()
    guard sent else { fail("the service \(args[1]) refused it, or isn't there (pbs -dump_pboard lists services)") }
    print("sent \(args[1])")
default:
    fail(
        "usage: holdall-qa-input drag|fling|move|click|doubleclick|rightclick|key|windows|service ... (see the comment at the top of input.swift)"
    )
}
