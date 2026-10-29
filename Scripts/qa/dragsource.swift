// A small window in its own process that starts a real drag of the given items when dragged, so drops
// from another app can be tested without knowing where Finder put its icons (`make qa-tools`).
//
//   holdall-qa-dragsource X Y ITEM...        X Y: window centre in AppKit screen coordinates
//   ITEM: file:/path  url:https://...  text:some words
//
// Built as `holdall-qa-dragsource`. It prints "ready" when shown and "drag ended operation=N" after each
// drag. Stop it with Control-C or `pkill -f holdall-qa-dragsource`.
import AppKit

final class SourceView: NSView, NSDraggingSource {
    var items: [NSPasteboardWriting] = []

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemOrange.setFill()
        bounds.fill()
    }

    override func mouseDragged(with event: NSEvent) {
        let dragItems = items.map { writer in
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.setDraggingFrame(
                NSRect(x: 0, y: 0, width: 40, height: 40), contents: NSImage(named: NSImage.multipleDocumentsName))
            return item
        }
        beginDraggingSession(with: dragItems, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    {
        [.copy, .generic, .link]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        print("drag ended operation=\(operation.rawValue)")
        fflush(stdout)
    }
}

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 3, let x = Double(args[0]), let y = Double(args[1]) else {
    let usage = "usage: holdall-qa-dragsource X Y file:/path|url:https://...|text:words ...\n"
    FileHandle.standardError.write(Data(usage.utf8))
    exit(1)
}
let items = args.dropFirst(2).compactMap { spec -> NSPasteboardWriting? in
    if spec.hasPrefix("file:") { return URL(fileURLWithPath: String(spec.dropFirst(5))) as NSURL }
    if spec.hasPrefix("url:") { return URL(string: String(spec.dropFirst(4))).map { $0 as NSURL } }
    if spec.hasPrefix("text:") { return String(spec.dropFirst(5)) as NSString }
    return nil
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(
    contentRect: NSRect(x: x - 50, y: y - 50, width: 100, height: 100), styleMask: [.borderless],
    backing: .buffered, defer: false)
window.level = .floating
// On whichever Space is showing, over a full-screen app too, as Holdall's own panels are.
window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
let view = SourceView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
view.items = items
window.contentView = view
window.orderFrontRegardless()
print("ready \(items.count) item(s)")
fflush(stdout)
app.run()
