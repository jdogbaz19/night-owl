// Draws the 1024px app icon to the path given as argv[1].
import AppKit

let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// macOS-style squircle with a night-sky gradient
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(red: 0.13, green: 0.12, blue: 0.35, alpha: 1), NSColor(red: 0.03, green: 0.03, blue: 0.12, alpha: 1)])!
    .draw(in: tile, angle: -90)
tile.addClip()

// crescent moon, top right
NSColor(red: 0.98, green: 0.93, blue: 0.72, alpha: 1).setFill()
let moon = NSBezierPath(ovalIn: NSRect(x: 600, y: 640, width: 240, height: 240))
moon.fill()
NSGradient(colors: [NSColor(red: 0.10, green: 0.09, blue: 0.30, alpha: 1), NSColor(red: 0.07, green: 0.06, blue: 0.24, alpha: 1)])!
    .draw(in: NSBezierPath(ovalIn: NSRect(x: 660, y: 670, width: 220, height: 220)), angle: -90)

// owl: body, ear tufts, eyes, beak
let body = NSColor(red: 0.55, green: 0.38, blue: 0.24, alpha: 1)
body.setFill()
NSBezierPath(ovalIn: NSRect(x: 262, y: 170, width: 500, height: 520)).fill()
for flip in [false, true] {
    let t = NSBezierPath()
    let x: (CGFloat) -> CGFloat = { flip ? S - $0 : $0 }
    t.move(to: NSPoint(x: x(290), y: 600)); t.line(to: NSPoint(x: x(270), y: 760)); t.line(to: NSPoint(x: x(410), y: 670)); t.close()
    t.fill()
}
for cx in [418.0, 606.0] {
    NSColor(red: 0.96, green: 0.90, blue: 0.78, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: cx - 100, y: 420, width: 200, height: 200)).fill()
    NSColor(red: 1.0, green: 0.78, blue: 0.15, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: cx - 62, y: 458, width: 124, height: 124)).fill()
    NSColor.black.setFill()
    NSBezierPath(ovalIn: NSRect(x: cx - 30, y: 490, width: 60, height: 60)).fill()
}
NSColor(red: 0.95, green: 0.55, blue: 0.15, alpha: 1).setFill()
let beak = NSBezierPath()
beak.move(to: NSPoint(x: 512, y: 440)); beak.line(to: NSPoint(x: 476, y: 500)); beak.line(to: NSPoint(x: 548, y: 500)); beak.close()
beak.fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
