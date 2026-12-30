#if DEBUG
import Foundation
import AppKit

/// In-memory synthetic pages are installed only for an explicitly launched UI test.
@MainActor
enum ReviewUITestFixture {
    static func install(on model: ProjectViewModel) {
        var pages = (0..<28).map { index in
            var page = OCRPage(sourceURL: URL(fileURLWithPath: "/nonexistent/ui-test-\(String(format: "%02d", index)).png"), order: index)
            page.status = .completed
            page.result = OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "テスト本文")])
            return page
        }
        pages[1].needsReview = true; pages[1].reviewReasons = ["paragraph", "boundary"]
        pages[22].needsReview = true; pages[22].reviewReasons = ["furniture", "model"]
        if ProcessInfo.processInfo.arguments.contains("-ui-testing-illustration-fixture") {
            let image = NSImage(size: NSSize(width: 240, height: 160))
            image.lockFocus()
            NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 240, height: 160).fill()
            NSColor.blue.setFill(); NSBezierPath(ovalIn: NSRect(x: 60, y: 20, width: 120, height: 120)).fill()
            image.unlockFocus()
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("aozora-illustration-ui-test.png")
            if let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
               let data = bitmap.representation(using: .png, properties: [:]) {
                try? data.write(to: url, options: .atomic)
                pages[1].sourceURL = url
            }
        }
        model.project = BookProject(pages: pages)
        model.selectedID = pages[1].id
    }
}
#endif
