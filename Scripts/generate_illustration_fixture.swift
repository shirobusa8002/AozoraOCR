#!/usr/bin/env swift
import AppKit

// Original geometric drawing for reproducible illustration OCR smoke tests.
let directory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/tmp/aozora-illustrations")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for mixed in [false, true] {
    let image = NSImage(size: NSSize(width: 800, height: 1000))
    image.lockFocus()
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 800, height: 1000).fill()
    NSColor.black.setStroke()
    let frame = NSBezierPath(rect: NSRect(x: 70, y: 180, width: 500, height: 600))
    frame.lineWidth = 3; frame.stroke()
    let mountains = NSBezierPath()
    mountains.move(to: NSPoint(x: 90, y: 300))
    mountains.line(to: NSPoint(x: 230, y: 660))
    mountains.line(to: NSPoint(x: 340, y: 400))
    mountains.line(to: NSPoint(x: 440, y: 590))
    mountains.line(to: NSPoint(x: 550, y: 300))
    mountains.lineWidth = 5; mountains.stroke()
    let sun = NSBezierPath(ovalIn: NSRect(x: 390, y: 670, width: 70, height: 70))
    sun.lineWidth = 4; sun.stroke()
    let water = NSBezierPath()
    for row in 0..<7 {
        let y = 220 + row * 12
        water.move(to: NSPoint(x: 100 + row * 10, y: y))
        water.line(to: NSPoint(x: 530 - row * 10, y: y))
    }
    water.lineWidth = 2; water.stroke()
    if mixed {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont(name: "HiraginoMincho-W3", size: 30) ?? NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black]
        for (column, text) in ["これはテストの文章です。", "山と太陽の挿絵があります。"].enumerated() {
            for (row, character) in text.enumerated() {
                String(character).draw(at: NSPoint(x: 710 - column * 50, y: 880 - row * 35), withAttributes: attributes)
            }
        }
    }
    image.unlockFocus()
    let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
    try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(mixed ? "mixed.png" : "illustration.png"))
}
// Optional strict reference for the developer comparison, separate from the
// signed runtime's regression corpus. The frame coordinates use a top-left origin.
if CommandLine.arguments.dropFirst(2).contains("--comparison") {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let bundled = root.appendingPathComponent("AozoraOCR/Resources/RuntimeFixtures")
    let data = try Data(contentsOf: bundled.appendingPathComponent("fixtures.json"))
    guard var document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          var fixtures = document["fixtures"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
    let reference: [String: Any] = [
        "pageType": "illustration", "pageNumber": NSNull(), "runningHeaders": [], "blocks": [],
        "continuesFromPreviousPage": false, "continuesToNextPage": false, "uncertainTexts": [],
        "illustrations": [["x": 70.0 / 800, "y": (1000.0 - 180 - 600) / 1000,
                           "width": 500.0 / 800, "height": 600.0 / 1000, "beforeBlock": 0, "description": ""]]
    ]
    fixtures.append(["id": "illustration", "image": "illustration.png",
                     "maximumCharacterErrors": 0, "expected": reference])
    document["fixtures"] = fixtures
    let image = try Data(contentsOf: bundled.appendingPathComponent("vertical.jpg"))
    try image.write(to: directory.appendingPathComponent("vertical.jpg"), options: .atomic)
    try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
        .write(to: directory.appendingPathComponent("fixtures.json"), options: .atomic)
}
print(directory.path)
