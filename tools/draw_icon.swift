import AppKit

// SkiFinder icon: the "mountain.2.fill" SF Symbol (same as the in-app banner) in white on a light blue gradient.
let out = CommandLine.arguments[1]
let macStyle = CommandLine.arguments.count > 2
let px = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: px, height: px)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.clear(CGRect(x: 0, y: 0, width: px, height: px))

var rect = CGRect(x: 0, y: 0, width: px, height: px)
if macStyle {
    rect = rect.insetBy(dx: 100, dy: 100)
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)); ctx.clip()
}
let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [NSColor(red: 0.47, green: 0.78, blue: 1.0, alpha: 1).cgColor,
                             NSColor(red: 0.20, green: 0.58, blue: 0.96, alpha: 1).cgColor] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])

let config = NSImage.SymbolConfiguration(pointSize: rect.width * 0.5, weight: .semibold)
    .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
let sym = NSImage(systemSymbolName: "mountain.2.fill", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
let s = sym.size
let scale = (rect.width * 0.66) / s.width
let w = s.width * scale, h = s.height * scale
let target = NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2 - rect.width * 0.02, width: w, height: h)
ctx.setShadow(offset: CGSize(width: 0, height: -rect.width * 0.01), blur: rect.width * 0.03,
              color: NSColor(red: 0.05, green: 0.25, blue: 0.55, alpha: 0.35).cgColor)
sym.draw(in: target)
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
