// Draws Holdall's app icon, a small fanned pile of cards on warm amber, and writes the macOS icon set (ADR 0014).
// The drawing is the source: change it here and run `make icon` again, never edit the PNGs by hand.
//
//   xcrun swift Scripts/icon/render.swift APPICONSET_DIR [PREVIEW_DIR]
//
// Every size is drawn from the paths, not scaled down from the largest, and the smallest sizes leave out the
// details that would turn to noise.
import AppKit
import CoreGraphics

/// The canvas is 1024 points; the body sits on Apple's macOS icon grid, 824 points with 100 around it.
let canvas: CGFloat = 1024
let bodyInset: CGFloat = 100

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// A squircle (superellipse) filling `rect`: the continuous-corner shape of macOS icons.
func squircle(in rect: CGRect, exponent: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let steps = 720
    for step in 0...steps {
        let t = CGFloat(step) / CGFloat(steps) * 2 * .pi
        let cosT = cos(t)
        let sinT = sin(t)
        let x = pow(abs(cosT), 2 / exponent) * (cosT < 0 ? -1 : 1)
        let y = pow(abs(sinT), 2 / exponent) * (sinT < 0 ? -1 : 1)
        let point = CGPoint(x: rect.midX + x * rect.width / 2, y: rect.midY + y * rect.height / 2)
        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
}

struct Card {
    let center: CGPoint
    /// Degrees, counterclockwise.
    let angle: CGFloat
    let fill: UInt32
}

/// Back to front: the pile tilts its cards alternately, the front one straight, as a shelf's pile does.
let cards = [
    Card(center: CGPoint(x: 566, y: 528), angle: 17, fill: 0xEDC488),
    Card(center: CGPoint(x: 462, y: 516), angle: -11, fill: 0xF6DCAF),
    Card(center: CGPoint(x: 512, y: 482), angle: 0, fill: 0xFFFBF3),
]
let cardSize = CGSize(width: 396, height: 496)
let cardRadius: CGFloat = 46

func draw(_ context: CGContext, pixels: Int) {
    let scale = CGFloat(pixels) / canvas
    let detailed = pixels >= 64
    // Small, the fan opens wider, or the pile reads as one card.
    let fan: CGFloat = detailed ? 1 : 1.4
    context.scaleBy(x: scale, y: scale)

    // Body: amber, lighter at the top, with the soft shadow macOS icons cast.
    let body = CGRect(x: bodyInset, y: bodyInset, width: canvas - 2 * bodyInset, height: canvas - 2 * bodyInset)
    let shape = squircle(in: body)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.28))
    context.addPath(shape)
    context.setFillColor(color(0xE48A2E))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    let gradient = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0xF9C467), color(0xE3842B)] as CFArray,
        locations: [0, 1])!
    context.drawLinearGradient(
        gradient, start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])
    // A faint sheen across the top.
    let sheen = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(
        sheen, start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.midY + 60), options: [])

    for (index, card) in cards.enumerated() {
        context.saveGState()
        context.translateBy(x: card.center.x, y: card.center.y)
        context.rotate(by: card.angle * fan * .pi / 180)
        let rect = CGRect(
            x: -cardSize.width / 2, y: -cardSize.height / 2, width: cardSize.width, height: cardSize.height)
        let path = CGPath(roundedRect: rect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -10), blur: detailed ? 22 : 10, color: color(0x6B3A0E, 0.35))
        context.addPath(path)
        context.setFillColor(color(card.fill))
        context.fillPath()
        context.restoreGState()
        if detailed, index == cards.count - 1 {
            drawFace(context, in: rect)
        }
        context.restoreGState()
    }
    context.restoreGState()
}

/// The front card: a picture above two lines of text, so it reads as something kept.
func drawFace(_ context: CGContext, in card: CGRect) {
    let inset: CGFloat = 46
    let picture = CGRect(
        x: card.minX + inset, y: card.midY - 30, width: card.width - 2 * inset, height: card.height / 2 - 16)
    context.saveGState()
    context.addPath(CGPath(roundedRect: picture, cornerWidth: 26, cornerHeight: 26, transform: nil))
    context.clip()
    let sky = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0xFBD48A), color(0xF2A247)] as CFArray,
        locations: [0, 1])!
    context.drawLinearGradient(
        sky, start: CGPoint(x: 0, y: picture.maxY), end: CGPoint(x: 0, y: picture.minY), options: [])
    // A low sun and a hill.
    context.setFillColor(color(0xFFF4DC))
    context.fillEllipse(in: CGRect(x: picture.maxX - 120, y: picture.maxY - 110, width: 62, height: 62))
    let hill = CGMutablePath()
    hill.move(to: CGPoint(x: picture.minX, y: picture.minY))
    hill.addLine(to: CGPoint(x: picture.minX, y: picture.minY + 70))
    hill.addQuadCurve(
        to: CGPoint(x: picture.maxX, y: picture.minY + 40), control: CGPoint(x: picture.midX, y: picture.minY + 170))
    hill.addLine(to: CGPoint(x: picture.maxX, y: picture.minY))
    hill.closeSubpath()
    context.addPath(hill)
    context.setFillColor(color(0xD9792A))
    context.fillPath()
    context.restoreGState()

    context.setFillColor(color(0xE8C394))
    for (row, width) in [(0, 0.78), (1, 0.5)] as [(Int, CGFloat)] {
        let y = picture.minY - 66 - CGFloat(row) * 58
        let line = CGRect(x: picture.minX, y: y, width: picture.width * width, height: 26)
        context.addPath(CGPath(roundedRect: line, cornerWidth: 13, cornerHeight: 13, transform: nil))
        context.fillPath()
    }
}

func png(pixels: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard
        let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fatalError("no context for \(pixels) px") }
    context.interpolationQuality = .high
    draw(context, pixels: pixels)
    let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let arguments = CommandLine.arguments.dropFirst()
guard let output = arguments.first.map({ URL(fileURLWithPath: $0, isDirectory: true) }) else {
    FileHandle.standardError.write(Data("usage: render.swift APPICONSET_DIR [PREVIEW_DIR]\n".utf8))
    exit(1)
}
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

// The macOS icon set: each size at 1x and 2x.
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try png(pixels: points * scale).write(to: output.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appendingPathComponent("Contents.json"))

if let preview = arguments.dropFirst().first.map({ URL(fileURLWithPath: $0, isDirectory: true) }) {
    try FileManager.default.createDirectory(at: preview, withIntermediateDirectories: true)
    for pixels in [1024, 128, 32] {
        try png(pixels: pixels).write(to: preview.appendingPathComponent("icon-\(pixels).png"))
    }
}
print("Wrote \(images.count) images to \(output.path)")
