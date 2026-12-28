#!/usr/bin/env swift
import AppKit
import Foundation

let destination = CommandLine.arguments.dropFirst().first ?? "Scripts/fixture.jpg"
let width = 1200, height = 1700
let image = NSImage(size: NSSize(width: width, height: height))
image.lockFocus()
NSColor.white.setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()
let font = NSFont(name: "Hiragino Mincho ProN", size: 42) ?? NSFont.systemFont(ofSize: 42)
let small = NSFont(name: "Hiragino Mincho ProN", size: 22) ?? NSFont.systemFont(ofSize: 22)
func draw(_ text: String, x: CGFloat, y: CGFloat, font: NSFont) {
    (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: NSColor.black])
}
draw("128", x: 90, y: 1600, font: small)
draw("星の降る夜", x: 760, y: 1600, font: small)
draw("第一章　旅立ち", x: 140, y: 1500, font: font)
for (row, character) in "ほしぞら".enumerated() {
    draw(String(character), x: 1045, y: CGFloat(1050 - row * 23), font: small)
}
let columns = ["　その日の朝、僕は星空を見上げた。", "「もう、こんな時間か……」", "　窓の向こうには、静かな海が広がっていた。"]
for (index, column) in columns.enumerated() {
    for (row, character) in column.enumerated() {
        draw(String(character), x: CGFloat(1000 - index * 190), y: CGFloat(1500 - row * 50), font: font)
    }
}
image.unlockFocus()
guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.95]) else { fatalError("JPEG creation failed") }
try jpeg.write(to: URL(fileURLWithPath: destination))
print(destination)
