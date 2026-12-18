// Renders the BootBaker app icon: a 3D white USB stick with a pressed-in power symbol, on a warm tile.
// Usage: swift scripts/make-icon.swift <output.appiconset> [preview.png]
import AppKit

let out = CommandLine.arguments[1]
let preview = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
let sizes: [(Int, Int)] = [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)]

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}
func grad(_ c: [CGColor], _ l: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: c as CFArray, locations: l)!
}
func rr(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// IEC power symbol as a stroked path: open ring plus a bar through the gap.
func powerPath(center c: CGPoint, radius r: CGFloat, width w: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let gap: CGFloat = .pi / 4.2
    p.addArc(center: c, radius: r, startAngle: .pi / 2 + gap, endAngle: .pi / 2 - gap + 2 * .pi, clockwise: false)
    p.move(to: CGPoint(x: c.x, y: c.y + r * 1.12))
    p.addLine(to: CGPoint(x: c.x, y: c.y + r * 0.2))
    return p.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

/// Fills `shape` extruded by `depth` towards bottom-right, so it looks like a solid block.
func extrude(_ ctx: CGContext, _ shape: CGPath, depth: CGFloat, dir: CGVector, side: CGGradient, bounds: CGRect) {
    let steps = Int(depth)
    for i in stride(from: steps, through: 1, by: -1) {
        var t = CGAffineTransform(translationX: dir.dx * CGFloat(i), y: dir.dy * CGFloat(i))
        guard let moved = shape.copy(using: &t) else { continue }
        ctx.saveGState()
        ctx.addPath(moved); ctx.clip()
        ctx.drawLinearGradient(side, start: CGPoint(x: bounds.minX, y: bounds.maxY),
                               end: CGPoint(x: bounds.maxX, y: bounds.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }
}

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)
    ctx.interpolationQuality = .high

    // --- Tile ---
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = rr(tile, 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0, 0, 0, 0.28))
    ctx.addPath(tilePath); ctx.setFillColor(rgb(230, 80, 46)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(tilePath); ctx.clip()
    ctx.drawLinearGradient(grad([rgb(255, 168, 84), rgb(244, 98, 50), rgb(206, 48, 46)], [0, 0.55, 1]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // Light from top-left.
    ctx.drawRadialGradient(grad([rgb(255, 230, 190, 0.45), rgb(255, 230, 190, 0)], [0, 1]),
                           startCenter: CGPoint(x: 300, y: 820), startRadius: 0,
                           endCenter: CGPoint(x: 300, y: 820), endRadius: 620, options: [])
    // Inner rim so the tile edge catches light.
    ctx.addPath(tilePath); ctx.setStrokeColor(rgb(255, 255, 255, 0.22)); ctx.setLineWidth(6); ctx.strokePath()
    ctx.restoreGState()

    // --- Stick geometry (front face) ---
    let body = CGRect(x: 340, y: 200, width: 320, height: 430)
    let bodyPath = rr(body, 74)
    let conn = CGRect(x: 404, y: 616, width: 192, height: 196)
    let connPath = rr(conn, 20)
    let dir = CGVector(dx: 0.55, dy: -0.85)   // extrusion towards bottom-right
    let depth: CGFloat = 46

    // Cast shadow on the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 34, height: -46), blur: 60, color: rgb(110, 20, 10, 0.55))
    ctx.addPath(bodyPath); ctx.addPath(connPath); ctx.setFillColor(rgb(200, 60, 40)); ctx.fillPath()
    ctx.restoreGState()

    // Connector: extruded steel.
    extrude(ctx, connPath, depth: depth * 0.8, dir: dir,
            side: grad([rgb(150, 154, 164), rgb(96, 100, 110)], [0, 1]), bounds: conn)
    ctx.saveGState(); ctx.addPath(connPath); ctx.clip()
    ctx.drawLinearGradient(grad([rgb(196, 200, 208), rgb(250, 251, 253), rgb(206, 210, 218), rgb(160, 164, 174)], [0, 0.35, 0.7, 1]),
                           start: CGPoint(x: conn.minX, y: 0), end: CGPoint(x: conn.maxX, y: 0), options: [])
    for dx in [-44 as CGFloat, 44] {
        let hole = CGRect(x: 500 + dx - 22 + 12, y: 718, width: 44, height: 44)
        ctx.addPath(rr(hole, 7)); ctx.setFillColor(rgb(70, 72, 82)); ctx.fillPath()
        // lit lower edge of each window
        ctx.addPath(rr(hole.insetBy(dx: 0, dy: 0), 7)); ctx.setStrokeColor(rgb(255, 255, 255, 0.5)); ctx.setLineWidth(3); ctx.strokePath()
    }
    ctx.restoreGState()

    // Body: extruded white block.
    extrude(ctx, bodyPath, depth: depth, dir: dir,
            side: grad([rgb(232, 226, 222), rgb(196, 186, 182), rgb(168, 154, 150)], [0, 0.5, 1]), bounds: body)
    ctx.saveGState(); ctx.addPath(bodyPath); ctx.clip()
    ctx.drawLinearGradient(grad([rgb(255, 255, 255), rgb(248, 245, 243), rgb(232, 226, 224)], [0, 0.55, 1]),
                           start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
    // Specular sheen along the top-left.
    ctx.drawRadialGradient(grad([rgb(255, 255, 255, 0.9), rgb(255, 255, 255, 0)], [0, 1]),
                           startCenter: CGPoint(x: body.minX + 80, y: body.maxY - 70), startRadius: 0,
                           endCenter: CGPoint(x: body.minX + 80, y: body.maxY - 70), endRadius: 220, options: [])
    ctx.restoreGState()
    // Bevel: bright top-left edge, soft shade bottom-right.
    ctx.saveGState(); ctx.addPath(bodyPath); ctx.clip()
    ctx.addPath(bodyPath); ctx.setStrokeColor(rgb(255, 255, 255, 0.95)); ctx.setLineWidth(8); ctx.strokePath()
    ctx.restoreGState()

    // Power symbol pressed into the face: dark recess with an inner shadow and a lit lower edge.
    let c = CGPoint(x: 500, y: 405)
    let sym = powerPath(center: c, radius: 92, width: 42)
    ctx.saveGState()
    ctx.addPath(sym); ctx.clip()
    ctx.drawLinearGradient(grad([rgb(226, 70, 40), rgb(250, 120, 60)], [0, 1]),
                           start: CGPoint(x: c.x, y: c.y + 110), end: CGPoint(x: c.x, y: c.y - 110), options: [])
    // inner shadow: a blurred copy of the face around the symbol, offset down-right
    ctx.setShadow(offset: CGSize(width: 6, height: -8), blur: 14, color: rgb(90, 20, 10, 0.75))
    let outer = CGMutablePath()
    outer.addRect(CGRect(x: 300, y: 200, width: 400, height: 400))
    outer.addPath(sym)
    ctx.addPath(outer); ctx.setFillColor(rgb(0, 0, 0)); ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
    // lit lower-right lip of the recess
    ctx.saveGState()
    var nudge = CGAffineTransform(translationX: 3, y: -4)
    if let lip = sym.copy(using: &nudge) {
        ctx.addPath(lip); ctx.addPath(sym); ctx.clip(using: .evenOdd)
        ctx.addPath(lip); ctx.setFillColor(rgb(255, 255, 255, 0.85)); ctx.fillPath()
    }
    ctx.restoreGState()

    let image = ctx.makeImage()!
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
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
