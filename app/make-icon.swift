// Regenerates AppIcon.icns from the roundup logo:
//   swift app/make-icon.swift ../carolina-market-roundup/public/logo.svg /tmp/AppIcon.iconset && iconutil -c icns /tmp/AppIcon.iconset -o app/AppIcon.icns
import AppKit
// Renders an SVG into a macOS .iconset with the standard ~10% margin.
let svg = NSImage(contentsOfFile: CommandLine.arguments[1])!
let out = CommandLine.arguments[2]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (pt, scale) in [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)] {
    let px = pt * scale
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(srgbRed: 0xFB/255, green: 0xF7/255, blue: 0xEF/255, alpha: 1).setFill()  // the logo's cream
    NSRect(x: 0, y: 0, width: px, height: px).fill()
    let m = Double(px) * 0.08
    svg.draw(in: NSRect(x: m, y: m, width: Double(px) - 2 * m, height: Double(px) - 2 * m))
    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "icon_\(pt)x\(pt).png" : "icon_\(pt)x\(pt)@2x.png"
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name)"))
}
