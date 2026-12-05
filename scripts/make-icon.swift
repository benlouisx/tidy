// Draws the Tidy app icon (dark tile, the lid-and-files mark) into an .iconset, then iconutil makes AppIcon.icns.
// usage: swift scripts/make-icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)
    // macOS icon grid: 824 tile in a 1024 canvas
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(tilePath)
    ctx.setFillColor(NSColor(srgbRed: 0.10, green: 0.10, blue: 0.11, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [NSColor(srgbRed: 0.20, green: 0.20, blue: 0.22, alpha: 1).cgColor,
                                   NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1).cgColor] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()
    ctx.addPath(tilePath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
    ctx.setLineWidth(3)
    ctx.strokePath()

    // the mark, 768 grid (y down) -> fit 560 wide, centered
    let k: CGFloat = 560 / 640
    let ox = 512 - 640 * k / 2 - 64 * k
    let markH = 544 * k
    let top = 512 + markH / 2
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ c: NSColor) {
        let rr = CGRect(x: ox + x * k, y: top - (y - 120 + h) * k, width: w * k, height: h * k)
        ctx.addPath(CGPath(roundedRect: rr, cornerWidth: r * k, cornerHeight: r * k, transform: nil))
        ctx.setFillColor(c.cgColor)
        ctx.fillPath()
    }
    let paper = NSColor(srgbRed: 0.93, green: 0.92, blue: 0.90, alpha: 1)
    for x in [260.0, 348.0, 436.0] { rect(x, 280, 72, 384, 24, paper) }
    rect(64, 120, 640, 144, 48, NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px: px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
print("wrote \(out.path)")
