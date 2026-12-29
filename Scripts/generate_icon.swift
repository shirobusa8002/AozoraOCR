#!/usr/bin/env swift
import AppKit
import Foundation

// Run from any directory: all output is confined to this repository's icon assets.
let script = URL(fileURLWithPath: #filePath).standardizedFileURL
let root = script.deletingLastPathComponent().deletingLastPathComponent()
let assets = root.appendingPathComponent("AozoraOCR/Resources/Assets.xcassets", isDirectory: true)
let icon = assets.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: icon, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}
func rounded(_ rect: CGRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}
func render(_ pixels: Int) throws -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.shouldAntialias = true
    let scale = CGFloat(pixels) / 1024
    let transform = NSAffineTransform(); transform.scale(by: scale); transform.concat()

    // A softly rounded sky-blue tile, inset like a native macOS icon.
    let tile = rounded(CGRect(x: 64, y: 64, width: 896, height: 896), 210)
    NSGradient(starting: color(0.10, 0.39, 0.68), ending: color(0.43, 0.77, 0.91))!.draw(in: tile, angle: 68)
    color(1, 1, 1, 0.13).setStroke(); tile.lineWidth = 4; tile.stroke()

    // Paper has an asymmetric folded corner and a subtle lifting shadow.
    let sheet = NSBezierPath()
    sheet.move(to: NSPoint(x: 310, y: 204))
    sheet.curve(to: NSPoint(x: 270, y: 244), controlPoint1: NSPoint(x: 288, y: 204), controlPoint2: NSPoint(x: 270, y: 222))
    sheet.line(to: NSPoint(x: 270, y: 760))
    sheet.curve(to: NSPoint(x: 310, y: 800), controlPoint1: NSPoint(x: 270, y: 782), controlPoint2: NSPoint(x: 288, y: 800))
    sheet.line(to: NSPoint(x: 648, y: 800)); sheet.line(to: NSPoint(x: 764, y: 684))
    sheet.line(to: NSPoint(x: 764, y: 244))
    sheet.curve(to: NSPoint(x: 724, y: 204), controlPoint1: NSPoint(x: 764, y: 222), controlPoint2: NSPoint(x: 746, y: 204))
    sheet.close()
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowColor = color(0.02, 0.18, 0.34, 0.26); shadow.shadowBlurRadius = 35; shadow.shadowOffset = NSSize(width: 0, height: -15); shadow.set()
    NSGradient(starting: color(0.98, 1.0, 1.0), ending: color(0.88, 0.96, 0.99))!.draw(in: sheet, angle: 90)
    NSGraphicsContext.restoreGraphicsState()
    color(0.30, 0.61, 0.75, 0.40).setStroke(); sheet.lineWidth = 3; sheet.stroke()
    let fold = NSBezierPath(); fold.move(to: NSPoint(x: 648, y: 800)); fold.line(to: NSPoint(x: 648, y: 718)); fold.curve(to: NSPoint(x: 682, y: 684), controlPoint1: NSPoint(x: 648, y: 697), controlPoint2: NSPoint(x: 661, y: 684)); fold.line(to: NSPoint(x: 764, y: 684)); fold.close()
    color(0.72, 0.87, 0.93).setFill(); fold.fill()

    // Four vertical text columns, deliberately simple enough to read at Dock size.
    let columns: [(CGFloat, CGFloat)] = [(665, 276), (583, 337), (501, 306), (419, 358)]
    for (x, height) in columns {
        let column = rounded(CGRect(x: x, y: 290, width: 19, height: height), 9.5)
        color(0.13, 0.36, 0.50, 0.78).setFill(); column.fill()
    }
    // A cyan scan beam and its brackets communicate recognition without tiny lettering.
    let beam = rounded(CGRect(x: 229, y: 474, width: 570, height: 30), 15)
    color(0.08, 0.71, 0.81, 0.82).setFill(); beam.fill()
    color(0.82, 0.99, 1, 0.90).setFill(); rounded(CGRect(x: 250, y: 488, width: 528, height: 4), 2).fill()
    let bracket = NSBezierPath(); bracket.lineWidth = 15; bracket.lineCapStyle = .round; bracket.lineJoinStyle = .round
    bracket.move(to: NSPoint(x: 221, y: 550)); bracket.line(to: NSPoint(x: 221, y: 600)); bracket.line(to: NSPoint(x: 270, y: 600))
    bracket.move(to: NSPoint(x: 812, y: 430)); bracket.line(to: NSPoint(x: 812, y: 380)); bracket.line(to: NSPoint(x: 763, y: 380))
    color(0.80, 0.97, 1, 0.95).setStroke(); bracket.stroke()

    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    return png
}
let slots: [(Int, Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
var images: [[String: String]] = []
for (size, scale) in slots {
    let filename = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try render(size * scale).write(to: icon.appendingPathComponent(filename), options: .atomic)
    images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": filename])
}
let encoder: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
try JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]], options: encoder).write(to: icon.appendingPathComponent("Contents.json"), options: .atomic)
let catalogInfo = assets.appendingPathComponent("Contents.json")
if !FileManager.default.fileExists(atPath: catalogInfo.path) {
    try JSONSerialization.data(withJSONObject: ["info": ["author": "xcode", "version": 1]], options: encoder).write(to: catalogInfo, options: .atomic)
}
print(icon.appendingPathComponent("icon_512x512@2x.png").path)
