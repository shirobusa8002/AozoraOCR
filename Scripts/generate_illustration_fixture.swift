#!/usr/bin/env swift
import AppKit

// Original geometric drawing for reproducible illustration OCR smoke tests.
let directory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/tmp/aozora-illustrations")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let mixedText = ["これはテストの文章です。", "山と太陽の挿絵があります。"]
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
        for (column, text) in mixedText.enumerated() {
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
let extended = CommandLine.arguments.dropFirst(2).contains("--extended-comparison")
if extended || CommandLine.arguments.dropFirst(2).contains("--comparison") {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let bundled = root.appendingPathComponent("AozoraOCR/Resources/RuntimeFixtures")
    let data = try Data(contentsOf: bundled.appendingPathComponent("fixtures.json"))
    guard var document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          var fixtures = document["fixtures"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
    let illustration: [String: Any] = [
        "x": 70.0 / 800, "y": (1000.0 - 180 - 600) / 1000,
        "width": 500.0 / 800, "height": 600.0 / 1000, "beforeBlock": 0, "description": ""
    ]
    let reference: [String: Any] = [
        "pageType": "illustration", "pageNumber": NSNull(), "runningHeaders": [], "blocks": [],
        "continuesFromPreviousPage": false, "continuesToNextPage": false, "uncertainTexts": [],
        "illustrations": [illustration]
    ]
    fixtures.append(["id": "illustration", "image": "illustration.png",
                     "maximumCharacterErrors": 0, "expected": reference])
    if extended {
        // Original prose, split within one sentence. The next boundary (before
        // the blank page) is deliberately a break, not another continuation.
        let starts = "　朝の光が差し込むと、古い時計の"
        let ends = "針がゆっくりと動き始めた。"
        for (index, text) in [starts, ends, ""].enumerated() {
            let blank = text.isEmpty
            let number = String(129 + index)
            let image = NSImage(size: NSSize(width: 800, height: 1000))
            image.lockFocus()
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: 800, height: 1000).fill()
            if !blank {
                let font = NSFont(name: "HiraginoMincho-W3", size: 38) ?? NSFont.systemFont(ofSize: 38)
                let small = NSFont.systemFont(ofSize: 22)
                number.draw(at: NSPoint(x: 75, y: 936), withAttributes: [.font: small, .foregroundColor: NSColor.black])
                "朝の時計".draw(at: NSPoint(x: 605, y: 936), withAttributes: [.font: small, .foregroundColor: NSColor.black])
                for (i, character) in text.enumerated() {
                    let y = 850 - i * 48
                    String(character).draw(at: NSPoint(x: 630, y: y),
                                           withAttributes: [.font: font, .foregroundColor: NSColor.black])
                    if index == 0 && (character == "時" || character == "計") {
                        NSColor.black.setFill()
                        NSBezierPath(ovalIn: NSRect(x: 675, y: y + 20, width: 6, height: 6)).fill()
                    }
                }
            }
            image.unlockFocus()
            let name = ["continued-start", "continued-end", "blank"][index]
            guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
            let marked = text.replacingOccurrences(of: "時計", with: "時計［＃「時計」に傍点］")
            var expected = reference
            expected["pageType"] = blank ? "blank" : "body"
            if !blank {
                expected["pageNumber"] = number
                expected["runningHeaders"] = ["朝の時計"]
                expected["blocks"] = [["type": "paragraph", "text": marked]]
            }
            expected["continuesFromPreviousPage"] = index == 1
            expected["continuesToNextPage"] = index == 0
            expected["illustrations"] = []
            fixtures.append(["id": name, "image": name + ".png", "maximumCharacterErrors": 0, "expected": expected])
        }
        var mixed = reference
        mixed["pageType"] = "body"
        mixed["blocks"] = [["type": "paragraph", "text": mixedText.joined()]]
        var afterText = illustration
        afterText["beforeBlock"] = 1
        mixed["illustrations"] = [afterText]
        fixtures.append(["id": "mixed", "image": "mixed.png", "maximumCharacterErrors": 0, "expected": mixed])
    }
    document["fixtures"] = fixtures
    let image = try Data(contentsOf: bundled.appendingPathComponent("vertical.jpg"))
    try image.write(to: directory.appendingPathComponent("vertical.jpg"), options: .atomic)
    try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
        .write(to: directory.appendingPathComponent("fixtures.json"), options: .atomic)
}
print(directory.path)
