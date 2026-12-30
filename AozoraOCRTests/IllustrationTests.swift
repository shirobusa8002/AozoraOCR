import AppKit
import Foundation
import Testing
@testable import AozoraOCR

struct IllustrationTests {
    @Test func legacySnapshotAndRoundTrip() throws {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        page.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "校正本文")])
        let bytes = try JSONEncoder().encode(BookProject(pages: [page]))
        var json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var pages = try #require(json["pages"] as? [[String: Any]])
        pages[0].removeValue(forKey: "illustrationState")
        json["pages"] = pages
        let old = try JSONDecoder().decode(BookProject.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.pages[0].illustrations.isEmpty)
        page.illustrationState = IllustrationState(isManual: true, items: [.make(page: page, beforeBlock: 1, description: "図")])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try ProjectStore(url: url, create: true)
        let project = BookProject(pages: [page])
        try store.save(project)
        #expect(try store.load(BookProject.self) == project)
    }

    @Test func automaticRegistrationIsStableAndManualRemovalPersists() {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        let region = OCRIllustration(x: 0.1, y: 0.2, width: 0.5, height: 0.4, beforeBlock: 1, description: "挿絵")
        let result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "本文")], illustrations: [region, region])
        page.registerIllustrations(from: result)
        #expect(page.illustrations.count == 1)
        let id = page.illustrations.first?.id
        page.registerIllustrations(from: result)
        #expect(page.illustrations.first?.id == id)
        page.illustrationState = IllustrationState(isManual: true)
        page.registerIllustrations(from: result)
        #expect(page.illustrations.isEmpty)
        #expect(page.illustrationState?.isManual == true)
    }

    @Test func fullPageFallbackAndInvalidRegions() {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        page.registerIllustrations(from: OCRResult(pageType: .illustration))
        #expect(page.illustrations.count == 1)
        page.registerIllustrations(from: OCRResult(pageType: .body, illustrations: [OCRIllustration(x: -1, y: 0, width: 2, height: 1, beforeBlock: 0, description: "")]))
        #expect(page.illustrations.isEmpty)
        #expect(page.reviewReasons.contains("illustration"))
    }
}
