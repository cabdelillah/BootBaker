// Renders the BootBaker app icon: a USB stick on a dark tile, lit from behind by a warm glow.
// Usage: swift scripts/make-icon.swift <output.appiconset> [preview.png]
import AppKit

let out = CommandLine.arguments[1]
let preview = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
let sizes: [(Int, Int)] = [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)]

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
}

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Work in a 1024-unit canvas.
    ctx.scaleBy(x: s / 1024, y: s / 1024)

    // Tile: macOS icon grid, 824pt squircle-ish rounded rect centred in 1024.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(rgb(24, 24, 30))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    // Deep graphite base.
    ctx.drawLinearGradient(gradient([rgb(46, 44, 52), rgb(20, 19, 24)], [0, 1]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // Warm glow behind the stick, low and slightly right: the "oven".
    ctx.drawRadialGradient(gradient([rgb(255, 138, 61, 0.95), rgb(232, 84, 40, 0.55), rgb(180, 50, 30, 0)], [0, 0.45, 1]),
                           startCenter: CGPoint(x: 540, y: 430), startRadius: 0,
                           endCenter: CGPoint(x: 540, y: 430), endRadius: 430, options: [])
    // Soft top highlight on the tile.
    ctx.drawLinearGradient(gradient([rgb(255, 255, 255, 0.10), rgb(255, 255, 255, 0)], [0, 1]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])
    ctx.restoreGState()

    // The stick, drawn upright then rotated 45°.
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 512)
    ctx.rotate(by: -.pi / 4)

    let bodyW: CGFloat = 230, bodyH: CGFloat = 430
    let body = CGRect(x: -bodyW / 2, y: -bodyH / 2 - 60, width: bodyW, height: bodyH)
    let connW: CGFloat = 160, connH: CGFloat = 170
    let conn = CGRect(x: -connW / 2, y: body.maxY - 8, width: connW, height: connH)

    // Drop shadow for the whole stick.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 18, height: -24), blur: 40, color: rgb(0, 0, 0, 0.45))
    ctx.addPath(CGPath(roundedRect: conn, cornerWidth: 14, cornerHeight: 14, transform: nil))
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: 58, cornerHeight: 58, transform: nil))
    ctx.setFillColor(rgb(30, 30, 30))
    ctx.fillPath()
    ctx.restoreGState()

    // Connector: brushed steel.
    let connPath = CGPath(roundedRect: conn, cornerWidth: 14, cornerHeight: 14, transform: nil)
    ctx.saveGState()
    ctx.addPath(connPath)
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(150, 154, 162), rgb(238, 240, 244), rgb(176, 180, 188), rgb(120, 124, 132)], [0, 0.35, 0.7, 1]),
                           start: CGPoint(x: conn.minX, y: 0), end: CGPoint(x: conn.maxX, y: 0), options: [])
    // Two contact windows.
    let holeW: CGFloat = 34, holeH: CGFloat = 34
    for dx in [-36 as CGFloat, 36] {
        let hole = CGRect(x: dx - holeW / 2, y: conn.maxY - 70, width: holeW, height: holeH)
        ctx.addPath(CGPath(roundedRect: hole, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.setFillColor(rgb(40, 40, 46))
        ctx.fillPath()
    }
    ctx.restoreGState()

    // Body: satin graphite with a warm rim where the glow hits.
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 58, cornerHeight: 58, transform: nil)
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(72, 72, 82), rgb(44, 44, 52), rgb(28, 28, 34)], [0, 0.5, 1]),
                           start: CGPoint(x: body.minX, y: 0), end: CGPoint(x: body.maxX, y: 0), options: [])
    // Glossy face highlight.
    ctx.drawLinearGradient(gradient([rgb(255, 255, 255, 0.16), rgb(255, 255, 255, 0)], [0, 1]),
                           start: CGPoint(x: body.minX, y: 0), end: CGPoint(x: body.midX, y: 0), options: [])
    ctx.restoreGState()

    // Accent band near the connector.
    let band = CGRect(x: body.minX, y: body.maxY - 92, width: bodyW, height: 34)
    ctx.saveGState()
    ctx.clip(to: band)
    ctx.addPath(bodyPath)
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(255, 170, 90), rgb(232, 88, 42)], [0, 1]),
                           start: CGPoint(x: band.minX, y: 0), end: CGPoint(x: band.maxX, y: 0), options: [])
    ctx.restoreGState()

    // Thin rim light on the body edge.
    ctx.addPath(bodyPath)
    ctx.setStrokeColor(rgb(255, 150, 90, 0.35))
    ctx.setLineWidth(6)
    ctx.strokePath()

    // Status LED.
    let led = CGRect(x: -16, y: body.minY + 70, width: 32, height: 32)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 26, color: rgb(255, 150, 70, 0.9))
    ctx.addEllipse(in: led)
    ctx.setFillColor(rgb(255, 196, 120))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.restoreGState()

    let image = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (size, scale) in sizes {
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try! render(size * scale).write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
}
let json = try! JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]],
                                       options: [.prettyPrinted, .sortedKeys])
try! json.write(to: URL(fileURLWithPath: out).appendingPathComponent("Contents.json"))
if let preview { try! render(1024).write(to: URL(fileURLWithPath: preview)) }
print("icon written")
