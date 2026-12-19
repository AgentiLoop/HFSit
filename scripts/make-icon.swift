// Draws the HFSit app icon and menu bar icon into HFSitApp/Assets.xcassets.
// Run from the repo root: swift scripts/make-icon.swift
import AppKit

let assets = URL(fileURLWithPath: "HFSitApp/Assets.xcassets")

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func png(pixels: Int, canvas: CGFloat, _ draw: () -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    let scale = CGFloat(pixels) / canvas
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

/// A classic 3.5" floppy body with the chamfered top-right corner.
func floppyPath(_ r: NSRect, corner: CGFloat, chamfer: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    p.move(to: NSPoint(x: r.minX + corner, y: r.minY))
    p.line(to: NSPoint(x: r.maxX - corner, y: r.minY))
    p.curve(to: NSPoint(x: r.maxX, y: r.minY + corner), controlPoint1: NSPoint(x: r.maxX, y: r.minY), controlPoint2: NSPoint(x: r.maxX, y: r.minY))
    p.line(to: NSPoint(x: r.maxX, y: r.maxY - chamfer))
    p.line(to: NSPoint(x: r.maxX - chamfer, y: r.maxY))
    p.line(to: NSPoint(x: r.minX + corner, y: r.maxY))
    p.curve(to: NSPoint(x: r.minX, y: r.maxY - corner), controlPoint1: NSPoint(x: r.minX, y: r.maxY), controlPoint2: NSPoint(x: r.minX, y: r.maxY))
    p.line(to: NSPoint(x: r.minX, y: r.minY + corner))
    p.curve(to: NSPoint(x: r.minX + corner, y: r.minY), controlPoint1: NSPoint(x: r.minX, y: r.minY), controlPoint2: NSPoint(x: r.minX, y: r.minY))
    p.close()
    return p
}

/// App icon on a 1024 canvas: a dark floppy with a rainbow-striped "HFSit" label on a platinum tile.
func drawAppIcon() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.shadowBlurRadius = 24
    shadow.set()
    color(0xD6D3CC).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0xF0EEE9), ending: color(0xBCB8AF))!.draw(in: tile, angle: -90)

    let body = floppyPath(NSRect(x: 252, y: 222, width: 520, height: 540), corner: 28, chamfer: 52)
    NSGraphicsContext.saveGraphicsState()
    let s2 = NSShadow()
    s2.shadowColor = NSColor.black.withAlphaComponent(0.35)
    s2.shadowOffset = NSSize(width: 0, height: -8)
    s2.shadowBlurRadius = 16
    s2.set()
    color(0x2B2D33).setFill()
    body.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0x40434B), ending: color(0x1F2025))!.draw(in: body, angle: -90)

    // Metal shutter and its slot.
    let shutter = NSBezierPath(roundedRect: NSRect(x: 372, y: 584, width: 290, height: 178), xRadius: 8, yRadius: 8)
    NSGradient(starting: color(0xE9EAEC), ending: color(0x9EA2A8))!.draw(in: shutter, angle: -90)
    color(0x2B2D33).setFill()
    NSBezierPath(roundedRect: NSRect(x: 560, y: 614, width: 62, height: 124), xRadius: 6, yRadius: 6).fill()

    // Write-protect hole.
    color(0x111215).setFill()
    NSBezierPath(roundedRect: NSRect(x: 276, y: 246, width: 34, height: 34), xRadius: 4, yRadius: 4).fill()

    // Label with the six-color stripe.
    let label = NSRect(x: 312, y: 262, width: 400, height: 278)
    color(0xF6F3EA).setFill()
    NSBezierPath(roundedRect: label, xRadius: 14, yRadius: 14).fill()
    let stripes: [UInt32] = [0x61BB46, 0xFDB827, 0xF5821F, 0xE03A3E, 0x963D97, 0x009DDC]
    for (i, c) in stripes.enumerated() {
        color(c).setFill()
        NSRect(x: label.minX, y: label.maxY - 26 - CGFloat(i + 1) * 9, width: label.width, height: 9).fill()
    }

    let font = NSFont.systemFont(ofSize: 132, weight: .heavy)
    let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 132) } ?? font
    let text = NSMutableAttributedString(string: "HFS", attributes: [.font: rounded, .foregroundColor: color(0x2B2D33), .kern: -2])
    text.append(NSAttributedString(string: "it", attributes: [.font: rounded, .foregroundColor: color(0x009DDC), .kern: -2]))
    let size = text.size()
    text.draw(at: NSPoint(x: label.midX - size.width / 2, y: label.minY + 22))
}

/// Menu bar template on an 18 pt canvas: the floppy silhouette with the label and shutter slot cut out.
func drawMenuBarIcon() {
    NSColor.black.setFill()
    floppyPath(NSRect(x: 2, y: 1.5, width: 14, height: 15), corner: 1.5, chamfer: 2.5).fill()
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.setBlendMode(.clear)
    ctx.fill(CGRect(x: 4.5, y: 3.5, width: 9, height: 6))     // label
    ctx.fill(CGRect(x: 9.5, y: 12, width: 1.75, height: 3))   // shutter slot
}

func write(_ data: Data, _ path: String) throws {
    let url = assets.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

try write(Data(#"{"info":{"author":"xcode","version":1}}"#.utf8), "Contents.json")

var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try write(png(pixels: pt * scale, canvas: 1024, drawAppIcon), "AppIcon.appiconset/\(name)")
        images.append(#"{"filename":"\#(name)","idiom":"mac","scale":"\#(scale)x","size":"\#(pt)x\#(pt)"}"#)
    }
}
try write(Data(#"{"images":[\#(images.joined(separator: ","))],"info":{"author":"xcode","version":1}}"#.utf8), "AppIcon.appiconset/Contents.json")

try write(png(pixels: 18, canvas: 18, drawMenuBarIcon), "MenuBarIcon.imageset/menubar.png")
try write(png(pixels: 36, canvas: 18, drawMenuBarIcon), "MenuBarIcon.imageset/menubar@2x.png")
try write(Data(#"{"images":[{"filename":"menubar.png","idiom":"universal","scale":"1x"},{"filename":"menubar@2x.png","idiom":"universal","scale":"2x"}],"info":{"author":"xcode","version":1},"properties":{"template-rendering-intent":"template"}}"#.utf8), "MenuBarIcon.imageset/Contents.json")
print("wrote \(assets.path)")
