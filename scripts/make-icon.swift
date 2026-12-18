// Renders the BootBaker app icon: a warm rounded square with a USB drive and a flame.
// Usage: swift scripts/make-icon.swift <output.appiconset>
import AppKit

let out = CommandLine.arguments[1]
let sizes: [(Int, Int)] = [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)]

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    let shadow = NSShadow()
    shadow.shadowBlurRadius = s * 0.02
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.01)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.set()
    NSGradient(colors: [NSColor(red: 1.0, green: 0.62, blue: 0.25, alpha: 1),
                        NSColor(red: 0.86, green: 0.27, blue: 0.16, alpha: 1)])!.draw(in: path, angle: -90)
    NSShadow().set()

    func symbol(_ name: String, _ pt: CGFloat, _ color: NSColor) -> NSImage {
        let cfg = NSImage.SymbolConfiguration(pointSize: pt, weight: .bold)
            .applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
    }
    let drive = symbol("externaldrive.fill", s * 0.34, .white)
    let dsz = drive.size
    drive.draw(in: NSRect(x: (s - dsz.width) / 2, y: s * 0.24, width: dsz.width, height: dsz.height))
    let flame = symbol("flame.fill", s * 0.22, NSColor(red: 1, green: 0.93, blue: 0.7, alpha: 1))
    let fsz = flame.size
    flame.draw(in: NSRect(x: (s - fsz.width) / 2, y: s * 0.5, width: fsz.width, height: fsz.height))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (size, scale) in sizes {
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try! render(size * scale).write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
}
let json = try! JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
try! json.write(to: URL(fileURLWithPath: out).appendingPathComponent("Contents.json"))
print("icon written")
